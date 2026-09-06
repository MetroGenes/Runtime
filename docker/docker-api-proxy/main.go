package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"syscall"
	"time"
)

var (
	reVersioned   = regexp.MustCompile(`^(/v[0-9]+(?:\.[0-9]+)?)?`)
	reContainer   = regexp.MustCompile(`^/containers/([A-Za-z0-9_.-]+)/(json|stats)$`)
	reContainerID = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

const (
	monitorLabelDefault      = "io.metrogenes.runtime.monitor"
	maxJSONResponseBytes     = 16 << 20
	maxInspectResponseBytes  = 4 << 20
	maxDockerEventLineBytes  = 1 << 20
	minimumDockerTokenLength = 32
)

var runtimeLabelAllowlist = map[string]struct{}{
	monitorLabelDefault:               {},
	"io.metrogenes.runtime.service":   {},
	"io.metrogenes.runtime.lifecycle": {},
}

var errProjectionTooLarge = errors.New("docker response exceeds projection limit")

type projector struct {
	monitorLabel string
}

func stripAPIVersion(path string) string {
	loc := reVersioned.FindStringIndex(path)
	if loc == nil || loc[0] != 0 {
		return path
	}
	rest := path[loc[1]:]
	if rest == "" {
		return "/"
	}
	return rest
}

func allowed(method, rawURL string) bool {
	if method != http.MethodGet && method != http.MethodHead {
		return false
	}
	u, err := url.ParseRequestURI(rawURL)
	if err != nil || u.RawPath != "" {
		return false
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return false
	}
	path := stripAPIVersion(u.Path)
	switch path {
	case "/_ping", "/version", "/info":
		return len(query) == 0
	case "/containers/json":
		for key, values := range query {
			if key != "all" || len(values) != 1 || (values[0] != "0" && values[0] != "1" && values[0] != "true" && values[0] != "false") {
				return false
			}
		}
		return true
	case "/events":
		for key, values := range query {
			if key != "since" && key != "until" && key != "filters" {
				return false
			}
			if (key == "since" || key == "until") && (len(values) != 1 || values[0] == "") {
				return false
			}
			if key == "filters" && len(values) != 1 {
				return false
			}
		}
		return true
	}
	match := reContainer.FindStringSubmatch(path)
	if match == nil {
		return false
	}
	if match[2] == "json" {
		return len(query) == 0
	}
	for key, values := range query {
		if key != "stream" || len(values) != 1 || (values[0] != "0" && values[0] != "false") {
			return false
		}
	}
	return query.Get("stream") != ""
}

func requestPath(r *http.Request) string {
	return stripAPIVersion(r.URL.Path)
}

func containerTarget(path string) (string, bool) {
	match := reContainer.FindStringSubmatch(path)
	if match == nil {
		return "", false
	}
	return match[1], true
}

func bearerAuthorized(header, token string) bool {
	if len(token) < minimumDockerTokenLength {
		return false
	}
	want := "Bearer " + token
	gotDigest := sha256.Sum256([]byte(header))
	wantDigest := sha256.Sum256([]byte(want))
	return subtle.ConstantTimeCompare(gotDigest[:], wantDigest[:]) == 1
}

func filteredLabels(labels map[string]string, monitorLabel string) map[string]string {
	allowedKeys := runtimeLabelAllowlist
	if monitorLabel != monitorLabelDefault {
		allowedKeys = map[string]struct{}{
			monitorLabel:                      {},
			"io.metrogenes.runtime.service":   {},
			"io.metrogenes.runtime.lifecycle": {},
		}
	}
	filtered := make(map[string]string)
	for key, value := range labels {
		if _, ok := allowedKeys[key]; ok {
			filtered[key] = value
		}
	}
	return filtered
}

type inspectProjection struct {
	State struct {
		Status    string `json:"Status"`
		OOMKilled bool   `json:"OOMKilled"`
		Health    *struct {
			Status string `json:"Status"`
		} `json:"Health,omitempty"`
	} `json:"State"`
	HostConfig struct {
		NanoCpus int64 `json:"NanoCpus"`
		Memory   int64 `json:"Memory"`
	} `json:"HostConfig"`
	Config struct {
		Labels map[string]string `json:"Labels"`
	} `json:"Config"`
}

type containerListProjection struct {
	ID     string            `json:"Id"`
	Names  []string          `json:"Names"`
	Labels map[string]string `json:"Labels"`
	State  string            `json:"State"`
	Status string            `json:"Status"`
}

type statsProjection struct {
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
		Usage uint64 `json:"usage"`
		Limit uint64 `json:"limit"`
		Stats struct {
			InactiveFile      uint64 `json:"inactive_file,omitempty"`
			TotalInactiveFile uint64 `json:"total_inactive_file,omitempty"`
		} `json:"stats"`
	} `json:"memory_stats"`
}

type dockerEventProjection struct {
	Type   string `json:"Type"`
	Action string `json:"Action"`
	Status string `json:"status,omitempty"`
	Actor  struct {
		Attributes map[string]string `json:"Attributes"`
	} `json:"Actor"`
	Time     int64 `json:"time"`
	TimeNano int64 `json:"timeNano"`
}

type infoProjection struct {
	ID                string `json:"ID,omitempty"`
	Containers        int    `json:"Containers,omitempty"`
	ContainersRunning int    `json:"ContainersRunning,omitempty"`
	ContainersPaused  int    `json:"ContainersPaused,omitempty"`
	ContainersStopped int    `json:"ContainersStopped,omitempty"`
	Images            int    `json:"Images,omitempty"`
	NCPU              int    `json:"NCPU,omitempty"`
	MemTotal          int64  `json:"MemTotal,omitempty"`
	ServerVersion     string `json:"ServerVersion,omitempty"`
	OperatingSystem   string `json:"OperatingSystem,omitempty"`
	OSType            string `json:"OSType,omitempty"`
	Architecture      string `json:"Architecture,omitempty"`
}

func readJSONBodyLimit(resp *http.Response, out any, limit int64) error {
	body, err := io.ReadAll(io.LimitReader(resp.Body, limit+1))
	_ = resp.Body.Close()
	if err != nil {
		return err
	}
	if int64(len(body)) > limit {
		return errProjectionTooLarge
	}
	if err := json.Unmarshal(body, out); err != nil {
		return err
	}
	return nil
}

func readJSONBody(resp *http.Response, out any) error {
	return readJSONBodyLimit(resp, out, maxJSONResponseBytes)
}

func setJSONBody(resp *http.Response, value any) error {
	body, err := json.Marshal(value)
	if err != nil {
		return err
	}
	resp.Body = io.NopCloser(bytes.NewReader(body))
	resp.ContentLength = int64(len(body))
	resp.TransferEncoding = nil
	resp.Header.Set("Content-Type", "application/json")
	resp.Header.Set("Content-Length", strconv.Itoa(len(body)))
	resp.Header.Del("Transfer-Encoding")
	return nil
}

func (p projector) projectInspect(resp *http.Response) error {
	var projected inspectProjection
	if err := readJSONBodyLimit(resp, &projected, maxInspectResponseBytes); err != nil {
		return fmt.Errorf("decode inspect response: %w", err)
	}
	projected.Config.Labels = filteredLabels(projected.Config.Labels, p.monitorLabel)
	return setJSONBody(resp, projected)
}

// projectInspectResponse remains a narrow helper for unit tests and callers
// that only need the inspect projection. The live proxy uses modifyResponse.
func projectInspectResponse(resp *http.Response) error {
	if resp == nil || resp.Request == nil || resp.StatusCode >= 300 || resp.Request.Method != http.MethodGet {
		return nil
	}
	match := reContainer.FindStringSubmatch(requestPath(resp.Request))
	if match == nil || match[2] != "json" {
		return nil
	}
	return (projector{monitorLabel: monitorLabelDefault}).projectInspect(resp)
}

func (p projector) projectContainerList(resp *http.Response) error {
	var containers []containerListProjection
	if err := readJSONBody(resp, &containers); err != nil {
		return fmt.Errorf("decode container list response: %w", err)
	}
	filtered := make([]containerListProjection, 0, len(containers))
	for _, container := range containers {
		if container.Labels[p.monitorLabel] != "true" {
			continue
		}
		container.Labels = filteredLabels(container.Labels, p.monitorLabel)
		filtered = append(filtered, container)
	}
	return setJSONBody(resp, filtered)
}

func (p projector) projectStats(resp *http.Response) error {
	var stats statsProjection
	if err := readJSONBody(resp, &stats); err != nil {
		return fmt.Errorf("decode stats response: %w", err)
	}
	return setJSONBody(resp, stats)
}

func (p projector) projectInfo(resp *http.Response) error {
	var info infoProjection
	if err := readJSONBody(resp, &info); err != nil {
		return fmt.Errorf("decode info response: %w", err)
	}
	return setJSONBody(resp, info)
}

func (p projector) projectEvents(resp *http.Response) error {
	upstream := resp.Body
	reader, writer := io.Pipe()
	resp.Body = reader
	resp.ContentLength = -1
	resp.TransferEncoding = []string{"chunked"}
	resp.Header.Del("Content-Length")
	go func() {
		defer upstream.Close()
		scanner := bufio.NewScanner(upstream)
		scanner.Buffer(make([]byte, 64*1024), maxDockerEventLineBytes)
		encoder := json.NewEncoder(writer)
		for scanner.Scan() {
			var event dockerEventProjection
			if err := json.Unmarshal(scanner.Bytes(), &event); err != nil {
				_ = writer.CloseWithError(fmt.Errorf("decode Docker event: %w", err))
				return
			}
			if event.Type != "container" || event.Actor.Attributes[p.monitorLabel] != "true" {
				continue
			}
			name := event.Actor.Attributes["name"]
			event.Actor.Attributes = filteredLabels(event.Actor.Attributes, p.monitorLabel)
			if name != "" {
				event.Actor.Attributes["name"] = name
			}
			if err := encoder.Encode(event); err != nil {
				_ = writer.CloseWithError(err)
				return
			}
		}
		_ = writer.CloseWithError(scanner.Err())
	}()
	return nil
}

func (p projector) modifyResponse(resp *http.Response) error {
	if resp == nil || resp.Request == nil || resp.StatusCode >= 300 || resp.Request.Method == http.MethodHead {
		return nil
	}
	switch path := requestPath(resp.Request); path {
	case "/info":
		return p.projectInfo(resp)
	case "/containers/json":
		return p.projectContainerList(resp)
	case "/events":
		return p.projectEvents(resp)
	default:
		match := reContainer.FindStringSubmatch(path)
		if match == nil {
			return nil
		}
		if match[2] == "json" {
			return p.projectInspect(resp)
		}
		return p.projectStats(resp)
	}
}

func dockerURL(path string) *url.URL {
	return &url.URL{Scheme: "http", Host: "docker", Path: path}
}

func optedInContainerID(ctx context.Context, transport http.RoundTripper, target, monitorLabel string) (string, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, dockerURL("/containers/"+target+"/json").String(), nil)
	if err != nil {
		return "", err
	}
	resp, err := transport.RoundTrip(req)
	if err != nil {
		return "", err
	}
	if resp.StatusCode >= 300 {
		defer resp.Body.Close()
		return "", fmt.Errorf("Docker inspect returned %s", resp.Status)
	}
	var inspected struct {
		ID string `json:"Id"`
		inspectProjection
	}
	if err := readJSONBodyLimit(resp, &inspected, maxInspectResponseBytes); err != nil {
		return "", err
	}
	if inspected.Config.Labels[monitorLabel] != "true" {
		return "", nil
	}
	if !reContainerID.MatchString(inspected.ID) {
		return "", errors.New("Docker inspect returned an invalid container ID")
	}
	return inspected.ID, nil
}

func newHandler(transport http.RoundTripper, token, monitorLabel string) http.Handler {
	p := projector{monitorLabel: monitorLabel}
	proxy := &httputil.ReverseProxy{
		Director: func(req *http.Request) {
			req.URL.Scheme = "http"
			req.URL.Host = "docker"
			req.Host = "docker"
			req.Header.Del("Authorization")
			req.Header.Del("Proxy-Authorization")
			req.Header.Del("X-Forwarded-For")
		},
		Transport:      transport,
		ModifyResponse: p.modifyResponse,
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			log.Printf("proxy error: %v", err)
			http.Error(w, "bad gateway", http.StatusBadGateway)
		},
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !bearerAuthorized(r.Header.Get("Authorization"), token) {
			w.Header().Set("WWW-Authenticate", "Bearer")
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		if !allowed(r.Method, r.URL.RequestURI()) {
			log.Printf("deny %s %s", r.Method, r.URL.RequestURI())
			http.Error(w, "method or path not allowed by runtime docker-api-proxy", http.StatusForbidden)
			return
		}
		if target, ok := containerTarget(requestPath(r)); ok {
			containerID, err := optedInContainerID(r.Context(), transport, target, monitorLabel)
			if err != nil {
				log.Printf("verify container %s: %v", target, err)
				http.Error(w, "cannot verify monitored container", http.StatusBadGateway)
				return
			}
			if containerID == "" {
				http.Error(w, "container is not opted in to Runtime monitoring", http.StatusForbidden)
				return
			}
			// Names and abbreviated IDs can resolve to a different container after
			// the check. Pin the forwarded request to the verified immutable ID.
			match := reContainer.FindStringSubmatch(requestPath(r))
			prefix := reVersioned.FindString(r.URL.Path)
			r = r.Clone(r.Context())
			r.URL.Path = prefix + "/containers/" + containerID + "/" + match[2]
			r.URL.RawPath = ""
		}
		proxy.ServeHTTP(w, r)
	})
}

func main() {
	sock := getenv("DOCKER_SOCKET", "/var/run/docker.sock")
	listen := getenv("LISTEN_ADDR", ":2375")
	token := os.Getenv("DOCKER_API_TOKEN")
	if len(token) < minimumDockerTokenLength {
		log.Fatalf("DOCKER_API_TOKEN must be at least %d bytes", minimumDockerTokenLength)
	}
	monitorLabel := getenv("MONITOR_LABEL", monitorLabelDefault)
	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var dialer net.Dialer
			return dialer.DialContext(ctx, "unix", sock)
		},
		DisableCompression: true,
	}
	srv := &http.Server{
		Addr:              listen,
		Handler:           newHandler(transport, token, monitorLabel),
		ReadHeaderTimeout: 10 * time.Second,
	}
	go func() {
		log.Printf("docker-api-proxy listening on %s -> unix:%s", listen, sock)
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			log.Fatalf("listen: %v", err)
		}
	}()
	sig := make(chan os.Signal, 1)
	signal.Notify(sig, syscall.SIGTERM, syscall.SIGINT)
	<-sig
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	_ = srv.Shutdown(ctx)
}

func getenv(key, fallback string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return fallback
}
