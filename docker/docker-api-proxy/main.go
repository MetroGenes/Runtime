package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"os"
	"os/signal"
	"regexp"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// Observe-only Docker API allowlist (NETWORK_TOPOLOGY §6).
var (
	reVersioned = regexp.MustCompile(`^(/v[0-9]+(?:\.[0-9]+)?)?`)
	reContainer = regexp.MustCompile(`^/containers/[A-Za-z0-9_.-]+/(json|stats)$`)
	reInspect   = regexp.MustCompile(`^/containers/[A-Za-z0-9_.-]+/json$`)
)

const maxInspectResponseBytes = 4 << 20

var runtimeLabelAllowlist = map[string]struct{}{
	monitorLabelDefault:               {},
	"io.metrogenes.runtime.service":   {},
	"io.metrogenes.runtime.lifecycle": {},
}

const monitorLabelDefault = "io.metrogenes.runtime.monitor"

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
	switch method {
	case http.MethodGet, http.MethodHead:
	default:
		return false
	}
	path := rawURL
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	path = stripAPIVersion(path)

	switch path {
	case "/_ping", "/version", "/info", "/containers/json", "/events":
		return true
	}
	return reContainer.MatchString(path)
}

func isInspectRequest(method, rawURL string) bool {
	if method != http.MethodGet {
		return false
	}
	path := rawURL
	if i := strings.IndexByte(path, '?'); i >= 0 {
		path = path[:i]
	}
	return reInspect.MatchString(stripAPIVersion(path))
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

func projectInspectResponse(resp *http.Response) error {
	if resp == nil || resp.Request == nil || !isInspectRequest(resp.Request.Method, resp.Request.URL.RequestURI()) || resp.StatusCode >= 300 {
		return nil
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, maxInspectResponseBytes+1))
	_ = resp.Body.Close()
	if err != nil {
		return fmt.Errorf("read inspect response: %w", err)
	}
	if len(body) > maxInspectResponseBytes {
		return fmt.Errorf("inspect response exceeds %d bytes", maxInspectResponseBytes)
	}
	var projected inspectProjection
	if err := json.Unmarshal(body, &projected); err != nil {
		return fmt.Errorf("decode inspect response: %w", err)
	}
	filteredLabels := make(map[string]string)
	for key, value := range projected.Config.Labels {
		if _, ok := runtimeLabelAllowlist[key]; ok {
			filteredLabels[key] = value
		}
	}
	projected.Config.Labels = filteredLabels
	body, err = json.Marshal(projected)
	if err != nil {
		return fmt.Errorf("encode inspect projection: %w", err)
	}
	resp.Body = io.NopCloser(bytes.NewReader(body))
	resp.ContentLength = int64(len(body))
	resp.TransferEncoding = nil
	resp.Header.Set("Content-Type", "application/json")
	resp.Header.Set("Content-Length", strconv.Itoa(len(body)))
	resp.Header.Del("Transfer-Encoding")
	return nil
}

func main() {
	sock := getenv("DOCKER_SOCKET", "/var/run/docker.sock")
	listen := getenv("LISTEN_ADDR", ":2375")

	transport := &http.Transport{
		DialContext: func(ctx context.Context, _, _ string) (net.Conn, error) {
			var d net.Dialer
			return d.DialContext(ctx, "unix", sock)
		},
		DisableCompression: true,
	}

	proxy := &httputil.ReverseProxy{
		Director: func(req *http.Request) {
			req.URL.Scheme = "http"
			req.URL.Host = "docker"
			req.Host = "docker"
			if req.Header.Get("X-Forwarded-For") != "" {
				req.Header.Del("X-Forwarded-For")
			}
		},
		Transport:      transport,
		ModifyResponse: projectInspectResponse,
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			log.Printf("proxy error: %v", err)
			http.Error(w, "bad gateway", http.StatusBadGateway)
		},
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/", func(w http.ResponseWriter, r *http.Request) {
		if !allowed(r.Method, r.URL.RequestURI()) {
			log.Printf("deny %s %s", r.Method, r.URL.RequestURI())
			http.Error(w, "method or path not allowed by runtime docker-api-proxy", http.StatusForbidden)
			return
		}
		proxy.ServeHTTP(w, r)
	})

	srv := &http.Server{
		Addr:              listen,
		Handler:           mux,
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

func getenv(k, def string) string {
	if v := os.Getenv(k); v != "" {
		return v
	}
	return def
}
