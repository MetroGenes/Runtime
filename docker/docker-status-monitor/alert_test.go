package main

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync"
	"sync/atomic"
	"testing"
	"time"
)

func TestValidateConfigRejectsBadInterval(t *testing.T) {
	cfg := config{
		cpuWarn: 70, cpuCrit: 90,
		memWarn: 80, memCrit: 92,
		diskWarn: 85, diskCrit: 95,
		loadWarn: 2, loadCrit: 4,
		interval: 0,
		cooldown: 600 * time.Second,
	}
	if err := validateConfig(cfg); err == nil {
		t.Fatal("expected error for CHECK_INTERVAL=0")
	}
	cfg.interval = 4 * time.Second
	if err := validateConfig(cfg); err == nil {
		t.Fatal("expected error for CHECK_INTERVAL=4")
	}
	cfg.interval = 5 * time.Second
	if err := validateConfig(cfg); err != nil {
		t.Fatalf("unexpected: %v", err)
	}
}

func TestValidateConfigWarnLessThanCrit(t *testing.T) {
	cfg := config{
		cpuWarn: 90, cpuCrit: 70,
		memWarn: 80, memCrit: 92,
		diskWarn: 85, diskCrit: 95,
		loadWarn: 2, loadCrit: 4,
		interval: 30 * time.Second,
		cooldown: 600 * time.Second,
	}
	if err := validateConfig(cfg); err == nil {
		t.Fatal("expected warn < crit error")
	}
}

func TestActiveClearStopsRecoveryLoop(t *testing.T) {
	dir := t.TempDir()
	cfg := config{stateDir: dir, cooldown: time.Minute}
	key := "host.cpu"
	writeActive(cfg, key, "warn")
	if readActive(cfg, key) != "warn" {
		t.Fatal("active not written")
	}
	// Simulate successful recovery clear
	clearActive(cfg, key)
	clearCooldown(cfg, key)
	if readActive(cfg, key) != "" {
		t.Fatal("active state must be removed after recovery")
	}
	if _, err := os.Stat(filepath.Join(dir, sanitize(key)+".active.state")); !os.IsNotExist(err) {
		t.Fatalf("active.state file still present: %v", err)
	}
}

func TestCooldownOnlyAfterMark(t *testing.T) {
	dir := t.TempDir()
	cfg := config{stateDir: dir, cooldown: time.Minute}
	key := "host.mem"
	now := time.Now()
	if inCooldown(cfg, key, now) {
		t.Fatal("should not be in cooldown before mark")
	}
	markCooldown(cfg, key, now)
	if !inCooldown(cfg, key, now) {
		t.Fatal("expected cooldown after mark")
	}
}

func TestSeverityEscalationBypassesCooldown(t *testing.T) {
	if severityRank("critical") <= severityRank("warn") {
		t.Fatal("critical must rank above warn")
	}

	var mu sync.Mutex
	var severities []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		var fields map[string]string
		if err := json.NewDecoder(r.Body).Decode(&fields); err != nil {
			t.Errorf("decode body: %v", err)
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		mu.Lock()
		severities = append(severities, fields["severity"])
		mu.Unlock()
		w.WriteHeader(http.StatusAccepted)
	}))
	defer srv.Close()

	cfg := config{stateDir: t.TempDir(), cooldown: time.Minute}
	now := time.Now().UTC()
	emitSeverity(context.Background(), srv.Client(), cfg, srv.URL, "token", "resource", "host.cpu", "host", "host", "CPU", "warn", now, "warn")
	emitSeverity(context.Background(), srv.Client(), cfg, srv.URL, "token", "resource", "host.cpu", "host", "host", "CPU", "critical", now, "critical")

	mu.Lock()
	defer mu.Unlock()
	if len(severities) != 2 || severities[0] != "warn" || severities[1] != "critical" {
		t.Fatalf("severity posts=%v, want [warn critical]", severities)
	}
	if got := readActive(cfg, "host.cpu"); got != "critical" {
		t.Fatalf("active severity=%q, want critical", got)
	}
}

func TestAlertAndRecoveryStateChangeOnlyAfterSuccessfulPost(t *testing.T) {
	var response atomic.Int32
	var calls atomic.Int32
	response.Store(http.StatusInternalServerError)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		w.WriteHeader(int(response.Load()))
	}))
	defer srv.Close()

	cfg := config{stateDir: t.TempDir(), cooldown: time.Minute}
	ctx := context.Background()
	now := time.Now().UTC()
	key := "host.mem"

	emitSeverity(ctx, srv.Client(), cfg, srv.URL, "token", "resource", key, "host", "host", "MEM", "warn", now, "warn")
	if got := readActive(cfg, key); got != "" {
		t.Fatalf("failed alert armed active state %q", got)
	}
	if inCooldown(cfg, key, now) {
		t.Fatal("failed alert must not start cooldown")
	}

	response.Store(http.StatusAccepted)
	emitSeverity(ctx, srv.Client(), cfg, srv.URL, "token", "resource", key, "host", "host", "MEM", "warn", now, "warn")
	if got := readActive(cfg, key); got != "warn" {
		t.Fatalf("successful alert active=%q, want warn", got)
	}

	response.Store(http.StatusInternalServerError)
	emitRecovery(ctx, srv.Client(), cfg, srv.URL, "token", "resource", key, "host", "host", "MEM", now, "recovery")
	if got := readActive(cfg, key); got != "warn" {
		t.Fatalf("failed recovery cleared active state: %q", got)
	}

	response.Store(http.StatusAccepted)
	emitRecovery(ctx, srv.Client(), cfg, srv.URL, "token", "resource", key, "host", "host", "MEM", now, "recovery")
	if got := readActive(cfg, key); got != "" {
		t.Fatalf("successful recovery left active state %q", got)
	}
	before := calls.Load()
	emitRecovery(ctx, srv.Client(), cfg, srv.URL, "token", "resource", key, "host", "host", "MEM", now, "recovery")
	if got := calls.Load(); got != before {
		t.Fatalf("inactive recovery posted again: calls %d -> %d", before, got)
	}
}

func TestConcurrentAlertForSameKeyPostsOnce(t *testing.T) {
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		calls.Add(1)
		time.Sleep(10 * time.Millisecond)
		w.WriteHeader(http.StatusAccepted)
	}))
	defer srv.Close()

	cfg := config{stateDir: t.TempDir(), cooldown: time.Minute}
	now := time.Now().UTC()
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			emitSeverity(context.Background(), srv.Client(), cfg, srv.URL, "token", "resource", "host.disk", "host", "host", "DISK", "warn", now, "warn")
		}()
	}
	wg.Wait()
	if got := calls.Load(); got != 1 {
		t.Fatalf("same-key concurrent alert posts=%d, want 1", got)
	}
}

func TestRunOnceHealthRequiresHostAndDockerSamples(t *testing.T) {
	procDir := t.TempDir()
	if err := os.WriteFile(filepath.Join(procDir, "stat"), []byte("cpu  100 0 0 900 0 0 0 0\ncpu0 100 0 0 900 0 0 0 0\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(procDir, "meminfo"), []byte("MemTotal: 1000000 kB\nMemAvailable: 500000 kB\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(procDir, "loadavg"), []byte("0.50 0.25 0.10 1/100 1\n"), 0o600); err != nil {
		t.Fatal(err)
	}

	docker := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/containers/json" {
			t.Errorf("unexpected Docker path %s", r.URL.Path)
			w.WriteHeader(http.StatusNotFound)
			return
		}
		w.Header().Set("Content-Type", "application/json")
		_, _ = w.Write([]byte("[]"))
	}))
	defer docker.Close()

	cfg := config{
		dockerAPI:    docker.URL,
		stateDir:     t.TempDir(),
		hostProc:     procDir,
		hostDataPath: t.TempDir(),
		cpuWarn:      70, cpuCrit: 90,
		memWarn: 80, memCrit: 92,
		loadWarn: 2, loadCrit: 4,
		diskWarn: 85, diskCrit: 95,
		ncpuOverride: 1,
	}
	prev := hostCPUSample{total: 900, idle: 850, ncpu: 1}
	lastOKUnix.Store(0)
	runOnce(context.Background(), docker.Client(), cfg, &prev)
	if lastOKUnix.Load() == 0 {
		t.Fatal("successful host and Docker samples must mark monitor healthy")
	}

	lastOKUnix.Store(0)
	cfg.hostProc = filepath.Join(t.TempDir(), "missing")
	runOnce(context.Background(), docker.Client(), cfg, &prev)
	if got := lastOKUnix.Load(); got != 0 {
		t.Fatalf("failed host sample marked monitor healthy at %d", got)
	}
}
