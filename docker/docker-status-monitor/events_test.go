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
	var gotBody string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		b, _ := io.ReadAll(r.Body)
		gotBody = string(b)
		w.WriteHeader(http.StatusAccepted)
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
	if !strings.Contains(gotBody, `"event":"destroy"`) || !strings.Contains(gotBody, `"severity":"warn"`) {
		t.Fatalf("unexpected webhook body: %s", gotBody)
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
		Type:   "container",
		Action: "destroy",
		Time:   123,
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
	if err := consumeEventsOnce(context.Background(), docker.Client(), post.Client(), cfg, &since); err == nil || !strings.Contains(err.Error(), "event delivery failed") {
		t.Fatalf("first consume error=%v, want delivery failure", err)
	}
	if since != ev.Time {
		t.Fatalf("retry cursor=%d, want failed event time %d", since, ev.Time)
	}
	if persisted := readDockerEventCursor(cfg); persisted != ev.Time {
		t.Fatalf("persisted retry cursor=%d, want %d", persisted, ev.Time)
	}
	if readPlainState(cfg, "lifecycle.app") != "running" {
		t.Fatal("failed destroy delivery must retain lifecycle state")
	}

	response.Store(http.StatusAccepted)
	if err := consumeEventsOnce(context.Background(), docker.Client(), post.Client(), cfg, &since); err == nil || !strings.Contains(err.Error(), "events EOF") {
		t.Fatalf("second consume error=%v, want stream EOF after successful replay", err)
	}
	if readPlainState(cfg, "lifecycle.app") != "" {
		t.Fatal("successful replay must clear lifecycle state")
	}
	if got := postCalls.Load(); got != 2 {
		t.Fatalf("destroy post attempts=%d, want 2", got)
	}
	queryMu.Lock()
	defer queryMu.Unlock()
	if len(sinceQueries) != 2 || sinceQueries[0] != "" || sinceQueries[1] != "123" {
		t.Fatalf("since queries=%v, want [empty 123]", sinceQueries)
	}
}
