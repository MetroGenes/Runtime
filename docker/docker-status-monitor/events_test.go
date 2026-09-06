package main

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestDestroyEventClearsLifecycleAfterSuccessfulPost(t *testing.T) {
	var bodies []string
	var mu sync.Mutex
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		mu.Lock()
		bodies = append(bodies, string(b))
		mu.Unlock()
		w.WriteHeader(http.StatusAccepted)
	}))
	defer srv.Close()

	dir := t.TempDir()
	cfg := config{
		stateDir:      dir,
		cooldown:      time.Minute,
		monitorLabel:  monitorLabelDefault,
		exclude:       map[string]struct{}{},
		statusURL:     srv.URL,
		statusToken:   "tok",
		resourceURL:   srv.URL,
		resourceToken: "tok",
	}
	writePlainState(cfg, "lifecycle.app", "running")
	writeActive(cfg, "app.cpu", "warn")
	writeActive(cfg, "app.mem", "critical")
	writeActive(cfg, "app.health", "critical")
	writeActive(cfg, "app.oom", "critical")

	ev := dockerEvent{
		Type:   "container",
		Action: "destroy",
		Actor: struct {
			ID         string            `json:"ID"`
			Attributes map[string]string `json:"Attributes"`
		}{
			Attributes: map[string]string{
				"name":                          "app",
				monitorLabelDefault:             "true",
				"io.metrogenes.runtime.service": "app",
			},
		},
	}
	handleDockerEvent(context.Background(), srv.Client(), cfg, ev)

	if readPlainState(cfg, "lifecycle.app") != "" {
		t.Fatal("lifecycle state should be cleared after successful destroy alert")
	}
	if readActive(cfg, "app.cpu") != "" || readActive(cfg, "app.mem") != "" {
		t.Fatal("resource active states must clear on successful destroy")
	}
	if readActive(cfg, "app.health") != "" || readActive(cfg, "app.oom") != "" {
		t.Fatal("health/OOM active states must clear on successful destroy")
	}
	mu.Lock()
	defer mu.Unlock()
	joined := strings.Join(bodies, "\n")
	if !strings.Contains(joined, `"event":"destroy"`) || !strings.Contains(joined, `"severity":"warn"`) {
		t.Fatalf("unexpected webhook bodies: %v", bodies)
	}
	if !strings.Contains(joined, `"severity":"recovery"`) {
		t.Fatalf("expected resource recovery after destroy, bodies=%v", bodies)
	}
}

func TestDestroyEventKeepsStateWhenPostFails(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer srv.Close()

	dir := t.TempDir()
	cfg := config{
		stateDir:     dir,
		cooldown:     time.Minute,
		monitorLabel: monitorLabelDefault,
		exclude:      map[string]struct{}{},
		statusURL:    srv.URL,
		statusToken:  "tok",
	}
	writePlainState(cfg, "lifecycle.app", "running")
	ev := dockerEvent{
		Type:   "container",
		Action: "destroy",
		Actor: struct {
			ID         string            `json:"ID"`
			Attributes map[string]string `json:"Attributes"`
		}{
			Attributes: map[string]string{
				"name":              "app",
				monitorLabelDefault: "true",
			},
		},
	}
	handleDockerEvent(context.Background(), srv.Client(), cfg, ev)
	if readPlainState(cfg, "lifecycle.app") != "running" {
		t.Fatal("lifecycle state must remain when destroy webhook fails")
	}
}

func TestEventDeliveryFailureReconnectsFromFailedTimestamp(t *testing.T) {
	var response atomic.Int32
	var postCalls atomic.Int32
	response.Store(http.StatusInternalServerError)
	post := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		postCalls.Add(1)
		w.WriteHeader(int(response.Load()))
	}))
	defer post.Close()

	ev := dockerEvent{
		Type:     "container",
		Action:   "destroy",
		Time:     123,
		TimeNano: 123_456_789_123,
		Actor: struct {
			ID         string            `json:"ID"`
			Attributes map[string]string `json:"Attributes"`
		}{
			Attributes: map[string]string{
				"name":              "app",
				monitorLabelDefault: "true",
			},
		},
	}
	var queryMu sync.Mutex
	var sinceQueries []string
	docker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		queryMu.Lock()
		sinceQueries = append(sinceQueries, r.URL.Query().Get("since"))
		queryMu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		if err := json.NewEncoder(w).Encode(ev); err != nil {
			t.Errorf("encode event: %v", err)
		}
	}))
	defer docker.Close()

	cfg := config{
		dockerAPI:    docker.URL,
		stateDir:     t.TempDir(),
		cooldown:     time.Minute,
		monitorLabel: monitorLabelDefault,
		exclude:      map[string]struct{}{},
		statusURL:    post.URL,
		statusToken:  "tok",
	}
	writePlainState(cfg, "lifecycle.app", "running")

	since := int64(0)
	readAny, err := consumeEventsOnce(context.Background(), docker.Client(), post.Client(), cfg, &since)
	if err == nil || !strings.Contains(err.Error(), "event delivery failed") {
		t.Fatalf("first consume error=%v, want delivery failure", err)
	}
	if readAny {
		t.Fatal("failed first event must not report a successful read")
	}
	if since != ev.TimeNano {
		t.Fatalf("retry cursor=%d, want failed event time %d", since, ev.TimeNano)
	}
	if persisted := readDockerEventCursor(cfg); persisted != ev.TimeNano {
		t.Fatalf("persisted retry cursor=%d, want %d", persisted, ev.TimeNano)
	}
	if readPlainState(cfg, "lifecycle.app") != "running" {
		t.Fatal("failed destroy delivery must retain lifecycle state")
	}

	response.Store(http.StatusAccepted)
	readAny, err = consumeEventsOnce(context.Background(), docker.Client(), post.Client(), cfg, &since)
	if err == nil || !strings.Contains(err.Error(), "events EOF") {
		t.Fatalf("second consume error=%v, want stream EOF after successful replay", err)
	}
	if !readAny {
		t.Fatal("successful replay must report a successful event read")
	}
	if readPlainState(cfg, "lifecycle.app") != "" {
		t.Fatal("successful replay must clear lifecycle state")
	}
	if got := postCalls.Load(); got != 2 {
		t.Fatalf("destroy post attempts=%d, want 2", got)
	}
	queryMu.Lock()
	defer queryMu.Unlock()
	if len(sinceQueries) != 2 || sinceQueries[0] != "" || sinceQueries[1] != "123.456789123" {
		t.Fatalf("since queries=%v, want [empty 123.456789123]", sinceQueries)
	}
}

func TestEventCursorAdvancesPastSameSecondEvents(t *testing.T) {
	const dockerToken = "event-stream-docker-api-token"
	events := []dockerEvent{
		{Type: "container", Action: "noop", Time: 10, TimeNano: 10_000_000_001},
		{Type: "container", Action: "noop", Time: 10, TimeNano: 10_000_000_002},
	}
	docker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if got := r.Header.Get("Authorization"); got != "Bearer "+dockerToken {
			t.Errorf("Authorization=%q, want event stream bearer token", got)
		}
		for _, event := range events {
			if err := json.NewEncoder(w).Encode(event); err != nil {
				t.Fatal(err)
			}
		}
	}))
	defer docker.Close()
	cfg := config{
		dockerAPI:      docker.URL,
		dockerAPIToken: dockerToken,
		stateDir:       t.TempDir(),
		exclude:        map[string]struct{}{},
		monitorLabel:   monitorLabelDefault,
	}
	since := int64(0)
	readAny, err := consumeEventsOnce(context.Background(), docker.Client(), docker.Client(), cfg, &since)
	if err == nil || !strings.Contains(err.Error(), "events EOF") || !readAny {
		t.Fatalf("consume read=%v err=%v", readAny, err)
	}
	want := events[1].TimeNano + 1
	if since != want || readDockerEventCursor(cfg) != want {
		t.Fatalf("cursor=%d persisted=%d want=%d", since, readDockerEventCursor(cfg), want)
	}
}

func TestEventCursorMigratesLegacySeconds(t *testing.T) {
	cfg := config{stateDir: t.TempDir()}
	writePlainState(cfg, legacyDockerEventCursorKey, "123")
	if got := readDockerEventCursor(cfg); got != 123*int64(time.Second) {
		t.Fatalf("legacy cursor=%d", got)
	}
	writeDockerEventCursor(cfg, 456_000_000_789)
	if got := readDockerEventCursor(cfg); got != 456_000_000_789 {
		t.Fatalf("nanosecond cursor=%d", got)
	}
}

func TestEventBackoffResetsAfterSuccessfulRead(t *testing.T) {
	if got := nextEventBackoff(32*time.Second, true); got != time.Second {
		t.Fatalf("backoff after successful read=%s, want 1s", got)
	}
	if got := nextEventBackoff(time.Second, false); got != 2*time.Second {
		t.Fatalf("backoff after failure=%s, want 2s", got)
	}
}
