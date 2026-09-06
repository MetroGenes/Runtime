package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"syscall"
	"time"
)

const monitorLabelDefault = "io.metrogenes.runtime.monitor"
const minimumDockerTokenLength = 32

type config struct {
	hostLabel       string
	dockerAPI       string
	dockerAPIToken  string
	resourceURL     string
	statusURL       string
	resourceToken   string
	statusToken     string
	stateDir        string
	hostProc        string
	hostDataPath    string
	diskProbes      []diskProbe
	cpuWarn         float64
	cpuCrit         float64
	memWarn         float64
	memCrit         float64
	loadWarn        float64
	loadCrit        float64
	diskWarn        float64
	diskCrit        float64
	interval        time.Duration
	cooldown        time.Duration
	recoverySamples int
	monitorLabel    string
	exclude         map[string]struct{}
	ncpuOverride    int
}

type diskProbe struct {
	name string
	path string
}

func main() {
	cfg := loadConfig()
	if err := os.MkdirAll(cfg.stateDir, 0o700); err != nil {
		log.Fatalf("state dir: %v", err)
	}

	client := &http.Client{
		Timeout: 30 * time.Second,
		CheckRedirect: func(_ *http.Request, _ []*http.Request) error {
			return http.ErrUseLastResponse
		},
	}
	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	log.Printf("docker-status-monitor start host=%s interval=%s cooldown=%s recovery_samples=%d api=%s",
		cfg.hostLabel, cfg.interval, cfg.cooldown, cfg.recoverySamples, cfg.dockerAPI)

	go serveHealth(cfg)
	go watchDockerEvents(ctx, client, cfg)

	ticker := time.NewTicker(cfg.interval)
	defer ticker.Stop()

	// Initial sample for CPU deltas
	prevHost := readHostCPU(cfg.hostProc)
	runOnce(ctx, client, cfg, &prevHost)

	for {
		select {
		case <-ctx.Done():
			log.Printf("shutdown")
			return
		case <-ticker.C:
			runOnce(ctx, client, cfg, &prevHost)
		}
	}
}

const alertStateLockShards = 64

var (
	// lastOKUnix is updated only after both host and Docker samples succeed.
	lastOKUnix       atomic.Int64
	lastEventsOKUnix atomic.Int64
	eventsConnected  atomic.Bool
	alertStateLock   [alertStateLockShards]sync.Mutex
)

func markHealthy() {
	lastOKUnix.Store(time.Now().Unix())
}

func markEventsConnected() {
	eventsConnected.Store(true)
	// A healthy, idle Docker events stream produces no records.  Record the
	// connection itself as a successful liveness sample so a quiet host does
	// not remain unhealthy forever waiting for its first lifecycle event.
	lastEventsOKUnix.Store(time.Now().Unix())
}

func markEventsDisconnected() {
	eventsConnected.Store(false)
}

func markEventsHealthy() {
	lastEventsOKUnix.Store(time.Now().Unix())
}

func lockForAlertKey(key string) *sync.Mutex {
	// Fixed-size FNV-1a sharding keeps same-key state transitions atomic
	// without retaining an unbounded lock map for destroyed containers.
	hash := uint32(2166136261)
	for i := 0; i < len(key); i++ {
		hash ^= uint32(key[i])
		hash *= 16777619
	}
	return &alertStateLock[hash%alertStateLockShards]
}

func serveHealth(cfg config) {
	addr := getenv("HEALTH_ADDR", ":8081")
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, _ *http.Request) {
		ok, status := monitorHealth(time.Now(), cfg)
		if !ok {
			http.Error(w, status, http.StatusServiceUnavailable)
			return
		}
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte("ok\n"))
	})
	srv := &http.Server{Addr: addr, Handler: mux, ReadHeaderTimeout: 5 * time.Second}
	log.Printf("healthz listening on %s", addr)
	if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
		log.Printf("healthz server: %v", err)
	}
}

func monitorHealth(now time.Time, cfg config) (bool, string) {
	ts := lastOKUnix.Load()
	if ts == 0 {
		return false, "poller not ready"
	}
	// Allow two intervals of slack so a slow Docker stats call does not flap.
	maxAge := int64((2 * cfg.interval).Seconds())
	if maxAge < 30 {
		maxAge = 30
	}
	if now.Unix()-ts > maxAge {
		return false, "poller stale"
	}
	if !eventsConnected.Load() || lastEventsOKUnix.Load() == 0 {
		return false, "events disconnected"
	}
	return true, "ok"
}

func loadConfig() config {
	must := func(k string) string {
		v := os.Getenv(k)
		if v == "" {
			log.Fatalf("%s is required", k)
		}
		return v
	}
	exclude := map[string]struct{}{
		"runtime-general-webhook":       {},
		"runtime-docker-api-proxy":      {},
		"runtime-docker-status-monitor": {},
		"runtime-vector":                {},
		"runtime-fluent-bit":            {},
	}
	for _, name := range strings.Split(getenv("MONITOR_EXCLUDE", ""), ",") {
		name = strings.TrimSpace(name)
		if name != "" {
			exclude[name] = struct{}{}
		}
	}
	ncpu := 0
	if v := os.Getenv("HOST_NCPU"); v != "" {
		n, err := strconv.Atoi(v)
		if err != nil || n < 0 {
			log.Fatalf("HOST_NCPU must be a non-negative integer")
		}
		ncpu = n
	}
	dockerAPIToken := must("DOCKER_API_TOKEN")
	if len(dockerAPIToken) < minimumDockerTokenLength {
		log.Fatalf("DOCKER_API_TOKEN must be at least %d bytes", minimumDockerTokenLength)
	}
	cfg := config{
		hostLabel:       must("HOST_LABEL"),
		dockerAPI:       strings.TrimRight(getenv("DOCKER_API", "http://docker-api-proxy:2375"), "/"),
		dockerAPIToken:  dockerAPIToken,
		resourceURL:     must("RESOURCE_WEBHOOK_URL"),
		statusURL:       must("STATUS_WEBHOOK_URL"),
		resourceToken:   must("RESOURCE_WEBHOOK_TOKEN"),
		statusToken:     must("STATUS_WEBHOOK_TOKEN"),
		stateDir:        getenv("STATE_DIR", "/var/lib/runtime-status"),
		hostProc:        getenv("HOST_PROC", "/host/proc"),
		hostDataPath:    getenv("HOST_DATA_PATH", "/host/runtime-data"),
		diskProbes:      parseDiskProbes(getenv("HOST_DATA_PATH", "/host/runtime-data"), os.Getenv("DISK_PROBE_PATHS")),
		cpuWarn:         envFloat("CPU_WARN_PCT", 70),
		cpuCrit:         envFloat("CPU_CRIT_PCT", 90),
		memWarn:         envFloat("MEM_WARN_PCT", 80),
		memCrit:         envFloat("MEM_CRIT_PCT", 92),
		loadWarn:        envFloat("LOAD_WARN_PER_CORE", 2.0),
		loadCrit:        envFloat("LOAD_CRIT_PER_CORE", 4.0),
		diskWarn:        envFloat("DISK_WARN_PCT", 85),
		diskCrit:        envFloat("DISK_CRIT_PCT", 95),
		interval:        time.Duration(envInt("CHECK_INTERVAL", 30)) * time.Second,
		cooldown:        time.Duration(envInt("ALERT_COOLDOWN", 600)) * time.Second,
		recoverySamples: envInt("RESOURCE_RECOVERY_SAMPLES", 3),
		monitorLabel:    getenv("MONITOR_LABEL", monitorLabelDefault),
		exclude:         exclude,
		ncpuOverride:    ncpu,
	}
	if err := validateConfig(cfg); err != nil {
		log.Fatalf("invalid monitor config: %v", err)
	}
	return cfg
}

func validateConfig(cfg config) error {
	if cfg.interval < 5*time.Second {
		return fmt.Errorf("CHECK_INTERVAL must be >= 5 seconds (got %s)", cfg.interval)
	}
	if cfg.cooldown < 0 {
		return fmt.Errorf("ALERT_COOLDOWN must be >= 0 (got %s)", cfg.cooldown)
	}
	if cfg.recoverySamples < 1 || cfg.recoverySamples > 60 {
		return fmt.Errorf("RESOURCE_RECOVERY_SAMPLES must be in [1,60] (got %d)", cfg.recoverySamples)
	}
	checkPair := func(name string, warn, crit, min, max float64) error {
		if warn < min || warn > max {
			return fmt.Errorf("%s warn=%v out of range [%v,%v]", name, warn, min, max)
		}
		if crit < min || crit > max {
			return fmt.Errorf("%s crit=%v out of range [%v,%v]", name, crit, min, max)
		}
		if !(warn < crit) {
			return fmt.Errorf("%s require warn < crit (warn=%v crit=%v)", name, warn, crit)
		}
		return nil
	}
	if err := checkPair("CPU_*_PCT", cfg.cpuWarn, cfg.cpuCrit, 1, 100); err != nil {
		return err
	}
	if err := checkPair("MEM_*_PCT", cfg.memWarn, cfg.memCrit, 1, 100); err != nil {
		return err
	}
	if err := checkPair("DISK_*_PCT", cfg.diskWarn, cfg.diskCrit, 1, 100); err != nil {
		return err
	}
	if err := checkPair("LOAD_*_PER_CORE", cfg.loadWarn, cfg.loadCrit, 0.01, 1000); err != nil {
		return err
	}
	return nil
}

func runOnce(ctx context.Context, client *http.Client, cfg config, prevHost *hostCPUSample) {
	now := time.Now().UTC()
	hostOK := checkHost(ctx, client, cfg, prevHost, now)
	dockerOK := checkContainers(ctx, client, cfg, now)
	if hostOK && dockerOK {
		markHealthy()
	}
}

func checkHost(ctx context.Context, client *http.Client, cfg config, prev *hostCPUSample, now time.Time) bool {
	sampleOK := true
	cur := readHostCPU(cfg.hostProc)
	ncpu := cfg.ncpuOverride
	if ncpu <= 0 {
		ncpu = cur.ncpu
	}
	if ncpu <= 0 {
		log.Printf("host CPU count unavailable from %s/stat", cfg.hostProc)
		sampleOK = false
	}
	if cur.total == 0 {
		log.Printf("host CPU sample unavailable from %s/stat", cfg.hostProc)
		sampleOK = false
	} else {
		previous := *prev
		*prev = cur
		if ncpu > 0 && previous.total > 0 && cur.total > previous.total {
			cpuPct := hostCPUPercent(previous, cur)
			evalResource(ctx, client, cfg, "host", "host", "CPU", cpuPct, cfg.cpuWarn, cfg.cpuCrit, now,
				fmt.Sprintf("host CPU %.1f%% (ncpu=%d)", cpuPct, ncpu))
		}
	}

	memTotal, memAvail, ok := readMeminfo(cfg.hostProc)
	if ok && memTotal > 0 {
		memPct := 0.0
		used := memTotal - memAvail
		memPct = 100 * float64(used) / float64(memTotal)
		evalResource(ctx, client, cfg, "host", "host", "MEM", memPct, cfg.memWarn, cfg.memCrit, now,
			fmt.Sprintf("host MEM %.1f%% (avail %d MiB / total %d MiB)", memPct, memAvail/1024/1024, memTotal/1024/1024))
	} else {
		log.Printf("host memory sample unavailable from %s/meminfo", cfg.hostProc)
		sampleOK = false
	}

	load1, loadOK := readLoadavg(cfg.hostProc)
	if loadOK && ncpu > 0 {
		loadPerCore := load1 / float64(ncpu)
		evalHostLoad(ctx, client, cfg, loadPerCore, now, load1, ncpu)
	} else {
		log.Printf("host load sample unavailable from %s/loadavg", cfg.hostProc)
		sampleOK = false
	}

	probes := cfg.diskProbes
	if len(probes) == 0 {
		probes = []diskProbe{{name: "runtime-data", path: cfg.hostDataPath}}
	}
	for _, probe := range probes {
		diskPct, diskOK := diskUsePercent(probe.path)
		if diskOK {
			metric := "DISK"
			if probe.name != "runtime-data" && probe.name != "" {
				metric = "DISK_" + strings.ToUpper(strings.ReplaceAll(probe.name, "-", "_"))
			}
			evalResource(ctx, client, cfg, "host", "host", metric, diskPct, cfg.diskWarn, cfg.diskCrit, now,
				fmt.Sprintf("%s disk %.1f%% used (%s)", probe.name, diskPct, probe.path))
		} else {
			log.Printf("host disk sample unavailable name=%s path=%s", probe.name, probe.path)
			sampleOK = false
		}
	}
	return sampleOK
}

// parseDiskProbes always includes runtime-data, then optional "name:path,name:path" entries.
func parseDiskProbes(runtimeDataPath, extra string) []diskProbe {
	out := []diskProbe{{name: "runtime-data", path: runtimeDataPath}}
	seen := map[string]struct{}{runtimeDataPath: {}}
	for _, part := range strings.Split(extra, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		name, path, ok := strings.Cut(part, ":")
		if !ok || strings.TrimSpace(name) == "" || strings.TrimSpace(path) == "" {
			log.Fatalf("DISK_PROBE_PATHS entry %q must be name:/path", part)
		}
		name = strings.TrimSpace(name)
		path = strings.TrimSpace(path)
		if _, dup := seen[path]; dup {
			continue
		}
		seen[path] = struct{}{}
		out = append(out, diskProbe{name: name, path: path})
	}
	return out
}

func evalHostLoad(ctx context.Context, client *http.Client, cfg config, loadPerCore float64, now time.Time, load1 float64, ncpu int) {
	msg := fmt.Sprintf("host load1=%.2f (%.2f per core, ncpu=%d); warn=%.2f crit=%.2f",
		load1, loadPerCore, ncpu, cfg.loadWarn, cfg.loadCrit)
	evalResource(ctx, client, cfg, "host", "host", "LOAD", loadPerCore, cfg.loadWarn, cfg.loadCrit, now, msg)
}

func checkContainers(ctx context.Context, client *http.Client, cfg config, now time.Time) bool {
	var containers []struct {
		ID     string            `json:"Id"`
		Names  []string          `json:"Names"`
		Labels map[string]string `json:"Labels"`
		State  string            `json:"State"`
		Status string            `json:"Status"`
	}
	if err := dockerGET(ctx, client, cfg, "/containers/json?all=1", &containers); err != nil {
		log.Printf("containers/json: %v", err)
		return false
	}

	sampleOK := true
	seen := make(map[string]string) // container name -> service for currently listed opt-in containers
	for _, c := range containers {
		name := containerName(c.Names)
		if name == "" {
			continue
		}
		if _, skip := cfg.exclude[name]; skip {
			continue
		}
		if c.Labels[cfg.monitorLabel] != "true" {
			continue
		}
		service := c.Labels["io.metrogenes.runtime.service"]
		if service == "" {
			service = name
		}
		seen[name] = service

		var inspect struct {
			State struct {
				Status    string `json:"Status"`
				OOMKilled bool   `json:"OOMKilled"`
				Health    *struct {
					Status string `json:"Status"`
				} `json:"Health"`
			} `json:"State"`
			HostConfig struct {
				NanoCpus int64 `json:"NanoCpus"`
				Memory   int64 `json:"Memory"`
			} `json:"HostConfig"`
			Config struct {
				Labels map[string]string `json:"Labels"`
			} `json:"Config"`
		}
		if err := dockerGET(ctx, client, cfg, "/containers/"+c.ID+"/json", &inspect); err != nil {
			log.Printf("inspect %s: %v", name, err)
			sampleOK = false
			continue
		}

		lifecycleOptIn := c.Labels["io.metrogenes.runtime.lifecycle"] != "false"
		if lifecycleOptIn {
			checkLifecycle(ctx, client, cfg, name, service, inspect.State.Status, inspect.State.OOMKilled, inspect.State.Health, now)
		}

		if inspect.State.Status != "running" {
			// Stopped/exited containers no longer produce resource samples; clear armed alerts.
			recoverContainerResources(ctx, client, cfg, service, name, now, "container not running")
			continue
		}

		var stats struct {
			CPUStats struct {
				CPUUsage struct {
					TotalUsage uint64 `json:"total_usage"`
				} `json:"cpu_usage"`
				SystemUsage uint64 `json:"system_cpu_usage"`
				OnlineCPUs  uint32 `json:"online_cpus"`
			} `json:"cpu_stats"`
			PreCPUStats struct {
				CPUUsage struct {
					TotalUsage uint64 `json:"total_usage"`
				} `json:"cpu_usage"`
				SystemUsage uint64 `json:"system_cpu_usage"`
			} `json:"precpu_stats"`
			MemoryStats struct {
				Usage uint64            `json:"usage"`
				Limit uint64            `json:"limit"`
				Stats map[string]uint64 `json:"stats"`
			} `json:"memory_stats"`
		}
		if err := dockerGET(ctx, client, cfg, "/containers/"+c.ID+"/stats?stream=0", &stats); err != nil {
			log.Printf("stats %s: %v", name, err)
			sampleOK = false
			continue
		}

		cpuPct := containerCPUPercent(
			stats.CPUStats.CPUUsage.TotalUsage,
			stats.PreCPUStats.CPUUsage.TotalUsage,
			stats.CPUStats.SystemUsage,
			stats.PreCPUStats.SystemUsage,
			stats.CPUStats.OnlineCPUs,
			inspect.HostConfig.NanoCpus,
		)

		memPct := 0.0
		workingSet, inactiveFile := containerMemoryWorkingSet(stats.MemoryStats.Usage, stats.MemoryStats.Stats)
		if stats.MemoryStats.Limit > 0 {
			memPct = 100 * float64(workingSet) / float64(stats.MemoryStats.Limit)
		}

		evalResource(ctx, client, cfg, service, name, "CPU", cpuPct, cfg.cpuWarn, cfg.cpuCrit, now,
			fmt.Sprintf("container CPU %.1f%%", cpuPct))
		evalResource(ctx, client, cfg, service, name, "MEM", memPct, cfg.memWarn, cfg.memCrit, now,
			fmt.Sprintf("container MEM %.1f%% working-set (%d / %d MiB; raw=%d MiB inactive_file=%d MiB)",
				memPct, workingSet/1024/1024, stats.MemoryStats.Limit/1024/1024,
				stats.MemoryStats.Usage/1024/1024, inactiveFile/1024/1024))
	}
	reconcileOrphanAlerts(ctx, client, cfg, seen, now)
	return sampleOK
}

func containerCPUPercent(total, previous, system, previousSystem uint64, onlineCPUs uint32, nanoCPUs int64) float64 {
	if total < previous || system <= previousSystem {
		return 0
	}
	cpuDelta := float64(total - previous)
	systemDelta := float64(system - previousSystem)
	online := float64(onlineCPUs)
	if online <= 0 {
		online = 1
	}
	rawSingleCorePercent := (cpuDelta / systemDelta) * online * 100
	capacityCores := online
	if nanoCPUs > 0 {
		capacityCores = float64(nanoCPUs) / 1e9
	}
	if capacityCores <= 0 {
		return 0
	}
	return rawSingleCorePercent / capacityCores
}

func containerMemoryWorkingSet(usage uint64, stats map[string]uint64) (workingSet, inactiveFile uint64) {
	inactiveFile, ok := stats["inactive_file"]
	if !ok {
		inactiveFile = stats["total_inactive_file"]
	}
	if inactiveFile >= usage {
		return usage, inactiveFile
	}
	return usage - inactiveFile, inactiveFile
}

// recoverContainerResources posts recovery for armed CPU/MEM alerts of a container
// that is no longer producing resource samples (stopped or destroyed).
func recoverContainerResources(ctx context.Context, client *http.Client, cfg config, service, name string, now time.Time, reason string) {
	for _, metric := range []string{"CPU", "MEM"} {
		key := name + "." + strings.ToLower(metric)
		if readActive(cfg, key) == "" {
			continue
		}
		emitRecovery(ctx, client, cfg, cfg.resourceURL, cfg.resourceToken, "resource", key, service, name, metric, now,
			fmt.Sprintf("%s resource recovered (%s)", metric, reason))
	}
}

func recoverContainerStatuses(ctx context.Context, client *http.Client, cfg config, service, name string, now time.Time, reason string) {
	for _, event := range []string{"health", "oom"} {
		key := name + "." + event
		if readActive(cfg, key) == "" {
			continue
		}
		emitRecovery(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", key, service, name, event, now,
			fmt.Sprintf("container %s state cleared (%s)", event, reason))
	}
}

func recoverContainerAlerts(ctx context.Context, client *http.Client, cfg config, service, name string, now time.Time, reason string) {
	recoverContainerResources(ctx, client, cfg, service, name, now, reason)
	recoverContainerStatuses(ctx, client, cfg, service, name, now, reason)
}

// reconcileOrphanAlerts clears active states for containers that disappeared
// from Docker (destroy race where the poller never saw a final sample).
func reconcileOrphanAlerts(ctx context.Context, client *http.Client, cfg config, seen map[string]string, now time.Time) {
	entries, err := os.ReadDir(cfg.stateDir)
	if err != nil {
		return
	}
	for _, ent := range entries {
		name := ent.Name()
		if !strings.HasSuffix(name, ".active.state") {
			continue
		}
		base := strings.TrimSuffix(name, ".active.state")
		var container, metric, category, event string
		switch {
		case strings.HasSuffix(base, ".cpu"):
			container = strings.TrimSuffix(base, ".cpu")
			metric = "CPU"
			category = "resource"
		case strings.HasSuffix(base, ".mem"):
			container = strings.TrimSuffix(base, ".mem")
			metric = "MEM"
			category = "resource"
		case strings.HasSuffix(base, ".health"):
			container = strings.TrimSuffix(base, ".health")
			event = "health"
			category = "status"
		case strings.HasSuffix(base, ".oom"):
			container = strings.TrimSuffix(base, ".oom")
			event = "oom"
			category = "status"
		default:
			continue
		}
		if container == "host" {
			continue
		}
		if _, ok := seen[container]; ok {
			continue
		}
		service := container
		if category == "resource" {
			emitRecovery(ctx, client, cfg, cfg.resourceURL, cfg.resourceToken, category,
				container+"."+strings.ToLower(metric), service, container, metric, now,
				fmt.Sprintf("%s resource recovered (container gone)", metric))
		} else {
			emitRecovery(ctx, client, cfg, cfg.statusURL, cfg.statusToken, category,
				container+"."+event, service, container, event, now,
				fmt.Sprintf("container %s state cleared (container gone)", event))
		}
	}
}

func checkLifecycle(ctx context.Context, client *http.Client, cfg config, name, service, status string, oom bool, health *struct {
	Status string `json:"Status"`
}, now time.Time) {
	stateKey := "lifecycle." + name
	prev := readPlainState(cfg, stateKey)

	if oom {
		key := name + ".oom"
		emitSeverity(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", key, service, name, "oom", "critical", now, "container OOMKilled")
	} else if status == "running" {
		key := name + ".oom"
		emitRecovery(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", key, service, name, "oom", now, "container running without OOMKilled")
	}

	if health != nil {
		hk := name + ".health"
		switch health.Status {
		case "unhealthy":
			emitSeverity(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", hk, service, name, "unhealthy", "critical", now, "container healthcheck unhealthy")
		case "healthy":
			emitRecovery(ctx, client, cfg, cfg.statusURL, cfg.statusToken, "status", hk, service, name, "health", now, "container health recovered to healthy")
		}
	}

	// Status transitions: die / restart from running
	if prev != "" && prev != status {
		event := status
		sev := "warn"
		switch status {
		case "exited", "dead":
			event = "die"
			sev = "critical"
		case "running":
			if prev == "exited" || prev == "dead" || prev == "created" {
				event = "start"
				sev = "warn"
			} else if prev == "restarting" {
				event = "restart"
				sev = "warn"
			}
		case "restarting":
			event = "restart"
			sev = "warn"
		case "removing", "destroyed":
			event = "destroy"
			sev = "warn"
		}
		key := name + ".lifecycle." + event
		emitOneShotStatus(ctx, client, cfg, key, service, name, event, sev, now,
			fmt.Sprintf("container state %s -> %s", prev, status))
	}
	writePlainState(cfg, stateKey, status)
}

func evalResource(ctx context.Context, client *http.Client, cfg config, service, container, metric string, value, warn, crit float64, now time.Time, msg string) {
	key := container + "." + strings.ToLower(metric)
	lock := lockForAlertKey(key)
	lock.Lock()
	defer lock.Unlock()

	switch {
	case value >= crit:
		clearRecoveryCount(cfg, key)
		emitSeverityLocked(ctx, client, cfg, cfg.resourceURL, cfg.resourceToken, "resource", key, service, container, metric, "critical", now, msg)
	case value >= warn:
		clearRecoveryCount(cfg, key)
		emitSeverityLocked(ctx, client, cfg, cfg.resourceURL, cfg.resourceToken, "resource", key, service, container, metric, "warn", now, msg)
	default:
		if readActive(cfg, key) == "" {
			clearRecoveryCount(cfg, key)
			return
		}
		count := readRecoveryCount(cfg, key) + 1
		writeRecoveryCount(cfg, key, count)
		required := cfg.recoverySamples
		if required <= 0 {
			required = 1
		}
		if count < required {
			return
		}
		emitRecoveryLocked(ctx, client, cfg, cfg.resourceURL, cfg.resourceToken, "resource", key, service, container, metric, now, msg+" recovered")
	}
}

// severityRank: higher number is worse. Used to allow warn→critical escalation through cooldown.
func severityRank(sev string) int {
	switch sev {
	case "critical":
		return 2
	case "warn":
		return 1
	default:
		return 0
	}
}

func emitSeverity(ctx context.Context, client *http.Client, cfg config, url, token, category, key, service, container, metricOrEvent, sev string, now time.Time, msg string) bool {
	lock := lockForAlertKey(key)
	lock.Lock()
	defer lock.Unlock()
	return emitSeverityLocked(ctx, client, cfg, url, token, category, key, service, container, metricOrEvent, sev, now, msg)
}

func emitSeverityLocked(ctx context.Context, client *http.Client, cfg config, url, token, category, key, service, container, metricOrEvent, sev string, now time.Time, msg string) bool {
	active := readActive(cfg, key)

	// Still breached but at a lower severity than the armed state (e.g. critical→warn): stay quiet.
	if severityRank(sev) < severityRank(active) {
		return true
	}

	escalating := active != "" && severityRank(sev) > severityRank(active)
	switch {
	case escalating:
		// warn→critical must not be suppressed by the warn cooldown.
	case active == sev:
		// Same severity: only re-notify after cooldown.
		if inCooldown(cfg, key, now) {
			return true
		}
	default:
		// New breach (no active): respect leftover cooldown from a prior cycle.
		if inCooldown(cfg, key, now) {
			return true
		}
	}

	fields := map[string]string{
		"category":    category,
		"severity":    sev,
		"service":     service,
		"container":   container,
		"message":     msg,
		"observed_at": now.Format(time.RFC3339),
		"dedupe_key":  key + "." + sev,
	}
	if category == "status" {
		fields["event"] = metricOrEvent
	} else {
		fields["metric"] = metricOrEvent
	}

	if !postEvent(ctx, client, url, token, fields) {
		// Do not arm active/cooldown on failure — next tick retries immediately.
		return false
	}
	writeActive(cfg, key, sev)
	markCooldown(cfg, key, now)
	return true
}

func emitRecovery(ctx context.Context, client *http.Client, cfg config, url, token, category, key, service, container, metricOrEvent string, now time.Time, msg string) bool {
	lock := lockForAlertKey(key)
	lock.Lock()
	defer lock.Unlock()
	return emitRecoveryLocked(ctx, client, cfg, url, token, category, key, service, container, metricOrEvent, now, msg)
}

func emitRecoveryLocked(ctx context.Context, client *http.Client, cfg config, url, token, category, key, service, container, metricOrEvent string, now time.Time, msg string) bool {
	active := readActive(cfg, key)
	if active == "" {
		clearRecoveryCount(cfg, key)
		return true
	}
	fields := map[string]string{
		"category":    category,
		"severity":    "recovery",
		"service":     service,
		"container":   container,
		"message":     msg,
		"observed_at": now.Format(time.RFC3339),
		"dedupe_key":  key + ".recovery",
	}
	if category == "status" {
		fields["event"] = metricOrEvent
	} else {
		fields["metric"] = metricOrEvent
	}
	if !postEvent(ctx, client, url, token, fields) {
		// Keep *.active.state so recovery retries next interval; do not mark cooldown.
		return false
	}
	clearActive(cfg, key)
	clearCooldown(cfg, key)
	clearRecoveryCount(cfg, key)
	return true
}

func activePath(cfg config, key string) string {
	return filepath.Join(cfg.stateDir, sanitize(key)+".active.state")
}

func cooldownPath(cfg config, key string) string {
	return filepath.Join(cfg.stateDir, sanitize(key)+".last")
}

func recoveryCountPath(cfg config, key string) string {
	return filepath.Join(cfg.stateDir, sanitize(key)+".recovery-count")
}

func plainStatePath(cfg config, key string) string {
	return filepath.Join(cfg.stateDir, sanitize(key)+".state")
}

func readActive(cfg config, key string) string {
	b, err := os.ReadFile(activePath(cfg, key))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func writeActive(cfg config, key, value string) {
	_ = os.WriteFile(activePath(cfg, key), []byte(value), 0o600)
}

func clearActive(cfg config, key string) {
	_ = os.Remove(activePath(cfg, key))
}

func readRecoveryCount(cfg config, key string) int {
	b, err := os.ReadFile(recoveryCountPath(cfg, key))
	if err != nil {
		return 0
	}
	count, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil || count < 0 {
		return 0
	}
	return count
}

func writeRecoveryCount(cfg config, key string, count int) {
	_ = os.WriteFile(recoveryCountPath(cfg, key), []byte(strconv.Itoa(count)), 0o600)
}

func clearRecoveryCount(cfg config, key string) {
	_ = os.Remove(recoveryCountPath(cfg, key))
}

func inCooldown(cfg config, key string, now time.Time) bool {
	if cfg.cooldown <= 0 {
		return false
	}
	b, err := os.ReadFile(cooldownPath(cfg, key))
	if err != nil {
		return false
	}
	ts, err := strconv.ParseInt(strings.TrimSpace(string(b)), 10, 64)
	if err != nil {
		return false
	}
	return now.Unix()-ts < int64(cfg.cooldown.Seconds())
}

func markCooldown(cfg config, key string, now time.Time) {
	_ = os.WriteFile(cooldownPath(cfg, key), []byte(strconv.FormatInt(now.Unix(), 10)), 0o600)
}

func clearCooldown(cfg config, key string) {
	_ = os.Remove(cooldownPath(cfg, key))
}

func readPlainState(cfg config, key string) string {
	b, err := os.ReadFile(plainStatePath(cfg, key))
	if err != nil {
		return ""
	}
	return strings.TrimSpace(string(b))
}

func writePlainState(cfg config, key, value string) {
	_ = os.WriteFile(plainStatePath(cfg, key), []byte(value), 0o600)
}

func sanitize(s string) string {
	s = strings.ReplaceAll(s, "/", "_")
	s = strings.ReplaceAll(s, "..", "_")
	return s
}

func postEvent(ctx context.Context, client *http.Client, url, token string, fields map[string]string) bool {
	body, err := json.Marshal(fields)
	if err != nil {
		log.Printf("webhook marshal: %v", err)
		return false
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		log.Printf("webhook request: %v", err)
		return false
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-Webhook-Token", token)
	resp, err := client.Do(req)
	if err != nil {
		log.Printf("webhook post: %v", err)
		return false
	}
	defer resp.Body.Close()
	_, _ = io.Copy(io.Discard, resp.Body)
	if resp.StatusCode >= 300 {
		log.Printf("webhook status=%d", resp.StatusCode)
		return false
	}
	log.Printf("alert sent category=%s severity=%s service=%s", fields["category"], fields["severity"], fields["service"])
	return true
}

func dockerGET(ctx context.Context, client *http.Client, cfg config, path string, out any) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, cfg.dockerAPI+path, nil)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+cfg.dockerAPIToken)
	resp, err := client.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	if resp.StatusCode >= 300 {
		b, _ := io.ReadAll(io.LimitReader(resp.Body, 512))
		return fmt.Errorf("docker %s: %s %s", path, resp.Status, bytes.TrimSpace(b))
	}
	return json.NewDecoder(resp.Body).Decode(out)
}

func containerName(names []string) string {
	for _, n := range names {
		n = strings.TrimPrefix(n, "/")
		if n != "" {
			return n
		}
	}
	return ""
}

type hostCPUSample struct {
	total uint64
	idle  uint64
	ncpu  int
}

func readHostCPU(procRoot string) hostCPUSample {
	b, err := os.ReadFile(filepath.Join(procRoot, "stat"))
	if err != nil {
		return hostCPUSample{}
	}
	ncpu := 0
	var sample hostCPUSample
	for _, line := range strings.Split(string(b), "\n") {
		if strings.HasPrefix(line, "cpu ") {
			fields := strings.Fields(line)
			if len(fields) < 5 {
				continue
			}
			var sum uint64
			for i := 1; i < len(fields); i++ {
				v, _ := strconv.ParseUint(fields[i], 10, 64)
				sum += v
				if i == 4 {
					sample.idle = v
				}
			}
			sample.total = sum
		} else if strings.HasPrefix(line, "cpu") && len(line) > 3 && line[3] >= '0' && line[3] <= '9' {
			ncpu++
		}
	}
	sample.ncpu = ncpu
	return sample
}

func hostCPUPercent(prev, cur hostCPUSample) float64 {
	if prev.total == 0 || cur.total <= prev.total {
		return 0
	}
	totalDelta := float64(cur.total - prev.total)
	idleDelta := float64(cur.idle - prev.idle)
	if totalDelta <= 0 {
		return 0
	}
	return 100 * (1.0 - idleDelta/totalDelta)
}

func readMeminfo(procRoot string) (total, available uint64, ok bool) {
	b, err := os.ReadFile(filepath.Join(procRoot, "meminfo"))
	if err != nil {
		return 0, 0, false
	}
	var tot, avail uint64
	for _, line := range strings.Split(string(b), "\n") {
		fields := strings.Fields(line)
		if len(fields) < 2 {
			continue
		}
		v, _ := strconv.ParseUint(fields[1], 10, 64)
		v *= 1024 // kB -> bytes
		switch fields[0] {
		case "MemTotal:":
			tot = v
		case "MemAvailable:":
			avail = v
		}
	}
	if tot == 0 {
		return 0, 0, false
	}
	return tot, avail, true
}

func readLoadavg(procRoot string) (float64, bool) {
	b, err := os.ReadFile(filepath.Join(procRoot, "loadavg"))
	if err != nil {
		return 0, false
	}
	fields := strings.Fields(string(b))
	if len(fields) < 1 {
		return 0, false
	}
	v, err := strconv.ParseFloat(fields[0], 64)
	if err != nil || v < 0 {
		return 0, false
	}
	return v, true
}

func diskUsePercent(path string) (float64, bool) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		return 0, false
	}
	total := float64(st.Blocks) * float64(st.Bsize)
	free := float64(st.Bavail) * float64(st.Bsize)
	if total <= 0 {
		return 0, false
	}
	return 100 * (1.0 - free/total), true
}

func getenv(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}

func envFloat(k string, def float64) float64 {
	v := os.Getenv(k)
	if v == "" {
		return def
	}
	f, err := strconv.ParseFloat(v, 64)
	if err != nil {
		log.Fatalf("%s must be a number (got %q)", k, v)
	}
	return f
}

func envInt(k string, def int) int {
	v := os.Getenv(k)
	if v == "" {
		return def
	}
	i, err := strconv.Atoi(v)
	if err != nil {
		log.Fatalf("%s must be an integer (got %q)", k, v)
	}
	return i
}
