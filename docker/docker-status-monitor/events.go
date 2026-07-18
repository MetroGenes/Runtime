package main

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// dockerEvent is a subset of the Docker Engine events JSON object.
type dockerEvent struct {
	Type   string `json:"Type"`
	Action string `json:"Action"`
	Status string `json:"status"`
	Actor  struct {
		ID         string            `json:"ID"`
		Attributes map[string]string `json:"Attributes"`
	} `json:"Actor"`
	Time int64 `json:"time"`
}

const dockerEventCursorKey = "docker-events.since"

// watchDockerEvents consumes GET /events as NDJSON so destroy (and other
// lifecycle) notifications are not lost when polling containers/json.
func watchDockerEvents(ctx context.Context, postClient *http.Client, cfg config) {
	streamClient := &http.Client{
		Transport:     postClient.Transport,
		CheckRedirect: postClient.CheckRedirect,
		Timeout:       0,
	}
	backoff := time.Second
	since := readDockerEventCursor(cfg)
	for {
		if ctx.Err() != nil {
			return
		}
		err := consumeEventsOnce(ctx, streamClient, postClient, cfg, &since)
		if ctx.Err() != nil {
			return
		}
		log.Printf("docker events stream ended: %v; reconnect in %s", err, backoff)
		timer := time.NewTimer(backoff)
		select {
		case <-ctx.Done():
			timer.Stop()
			return
		case <-timer.C:
		}
		if backoff < 30*time.Second {
			backoff *= 2
		}
	}
}

func consumeEventsOnce(ctx context.Context, streamClient, postClient *http.Client, cfg config, since *int64) error {
	q := url.Values{}
	q.Set("filters", `{"type":["container"]}`)
	if *since > 0 {
		q.Set("since", strconv.FormatInt(*since, 10))
	}
	eventsURL := cfg.dockerAPI + "/events?" + q.Encode()
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, eventsURL, nil)
	if err != nil {
		return err
	}
	resp, err := streamClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		return fmt.Errorf("events status %s", resp.Status)
	}

	sc := bufio.NewScanner(resp.Body)
	buf := make([]byte, 0, 64*1024)
	sc.Buffer(buf, 1024*1024)

	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var ev dockerEvent
		if err := json.Unmarshal([]byte(line), &ev); err != nil {
			log.Printf("events decode: %v", err)
			continue
		}
		if !handleDockerEvent(ctx, postClient, cfg, ev) {
			// Docker's `since` boundary is inclusive. On the first failed
			// event, seed the cursor with its timestamp so reconnect replays it.
			if *since == 0 && ev.Time > 0 {
				*since = ev.Time
				writeDockerEventCursor(cfg, *since)
			}
			return fmt.Errorf("event delivery failed action=%s container=%s", ev.Action, ev.Actor.Attributes["name"])
		}
		if ev.Time > *since {
			*since = ev.Time
			writeDockerEventCursor(cfg, *since)
		}
	}
	if err := sc.Err(); err != nil {
		return err
	}
	return fmt.Errorf("events EOF")
}

func readDockerEventCursor(cfg config) int64 {
	value := readPlainState(cfg, dockerEventCursorKey)
	since, err := strconv.ParseInt(value, 10, 64)
	if err != nil || since < 0 {
		return 0
	}
	return since
}

func writeDockerEventCursor(cfg config, since int64) {
	writePlainState(cfg, dockerEventCursorKey, strconv.FormatInt(since, 10))
}

func handleDockerEvent(ctx context.Context, client *http.Client, cfg config, ev dockerEvent) bool {
	if ev.Type != "" && ev.Type != "container" {
		return true
	}
	attrs := ev.Actor.Attributes
	if attrs == nil {
		attrs = map[string]string{}
	}
	name := attrs["name"]
	if name == "" {
		return true
	}
	if _, skip := cfg.exclude[name]; skip {
		return true
	}
	if attrs[cfg.monitorLabel] != "true" {
		return true
	}
	if attrs["io.metrogenes.runtime.lifecycle"] == "false" {
		return true
	}
	service := attrs["io.metrogenes.runtime.service"]
	if service == "" {
		service = name
	}

	action := ev.Action
	if action == "" {
		action = ev.Status
	}
	action = strings.ToLower(action)
	now := time.Now().UTC()
	if ev.Time > 0 {
		now = time.Unix(ev.Time, 0).UTC()
	}

	switch {
	case action == "destroy":
		key := name + ".lifecycle.destroy"
		if emitOneShotStatus(ctx, client, cfg, key, service, name, "destroy", "warn", now, "container destroyed") {
			_ = os.Remove(plainStatePath(cfg, "lifecycle."+name))
			return true
		}
		return false

	case action == "die":
		key := name + ".lifecycle.die"
		if emitOneShotStatus(ctx, client, cfg, key, service, name, "die", "critical", now, "container died") {
			writePlainState(cfg, "lifecycle."+name, "exited")
			return true
		}
		return false

	case action == "oom":
		key := name + ".oom"
		return emitSeverity(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", key, service, name, "oom", "critical", now, "container OOMKilled")

	case action == "start":
		key := name + ".lifecycle.start"
		if emitOneShotStatus(ctx, client, cfg, key, service, name, "start", "warn", now, "container started") {
			writePlainState(cfg, "lifecycle."+name, "running")
			return true
		}
		return false

	case action == "restart":
		key := name + ".lifecycle.restart"
		if emitOneShotStatus(ctx, client, cfg, key, service, name, "restart", "warn", now, "container restarted") {
			writePlainState(cfg, "lifecycle."+name, "running")
			return true
		}
		return false

	case strings.HasPrefix(action, "health_status:"):
		status := strings.TrimSpace(strings.TrimPrefix(action, "health_status:"))
		hk := name + ".health"
		switch status {
		case "unhealthy":
			return emitSeverity(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", hk, service, name, "unhealthy", "critical", now, "container healthcheck unhealthy")
		case "healthy":
			return emitRecovery(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", hk, service, name, "health", now, "container health recovered to healthy")
		}
	}
	return true
}

func emitOneShotStatus(ctx context.Context, client *http.Client, cfg config, key, service, container, event, sev string, now time.Time, msg string) bool {
	lock := lockForAlertKey(key)
	lock.Lock()
	defer lock.Unlock()

	if inCooldown(cfg, key, now) {
		return true
	}
	fields := map[string]string{
		"category":    "status",
		"severity":    sev,
		"service":     service,
		"container":   container,
		"event":       event,
		"message":     msg,
		"observed_at": now.Format(time.RFC3339),
		"dedupe_key":  key,
	}
	if !postEvent(ctx, client, cfg.statusURL, cfg.statusToken, fields) {
		return false
	}
	markCooldown(cfg, key, now)
	return true
}
