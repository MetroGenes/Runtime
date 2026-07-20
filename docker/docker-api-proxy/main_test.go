package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestStripAPIVersion(t *testing.T) {
	tests := map[string]string{
		"/_ping":                     "/_ping",
		"/v1.45/_ping":               "/_ping",
		"/v1/containers/json":        "/containers/json",
		"/v1.45":                     "/",
		"/v1.45evil/containers/json": "evil/containers/json",
	}
	for input, want := range tests {
		if got := stripAPIVersion(input); got != want {
			t.Errorf("stripAPIVersion(%q)=%q, want %q", input, got, want)
		}
	}
}

func TestProjectInspectResponseKeepsOnlyMonitorFields(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/v1.45/containers/app/json", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body: io.NopCloser(strings.NewReader(`{
  "State":{"Status":"running","OOMKilled":false,"Health":{"Status":"healthy"},"ExitCode":0},
  "HostConfig":{"NanoCpus":500000000,"Memory":134217728,"Binds":["/secret:/secret"]},
  "Config":{"Env":["TG_BOT_TOKEN=top-secret"],"Labels":{
    "io.metrogenes.runtime.monitor":"true",
    "io.metrogenes.runtime.service":"app",
    "io.metrogenes.runtime.lifecycle":"true",
    "com.example.secret":"label-secret"
  }},
  "Path":"/bin/sh","Args":["--password=secret"],"Mounts":[{"Source":"/host-secret"}]
}`)),
	}
	if err := projectInspectResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	text := string(body)
	for _, forbidden := range []string{"TG_BOT_TOKEN", "top-secret", "label-secret", "/bin/sh", "Mounts", "Binds", "ExitCode"} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("projected inspect leaked %q: %s", forbidden, text)
		}
	}
	for _, required := range []string{`"Status":"running"`, `"Status":"healthy"`, `"NanoCpus":500000000`, `"Memory":134217728`, `"io.metrogenes.runtime.service":"app"`} {
		if !strings.Contains(text, required) {
			t.Fatalf("projected inspect missing %q: %s", required, text)
		}
	}
	if got := resp.Header.Get("Content-Length"); got == "" {
		t.Fatal("projected response must set Content-Length")
	}
}

func TestProjectInspectResponseLeavesStatsUntouched(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/app/stats?stream=0", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body:       io.NopCloser(strings.NewReader(`{"memory_stats":{"usage":1}}`)),
	}
	if err := projectInspectResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	if got := string(body); got != `{"memory_stats":{"usage":1}}` {
		t.Fatalf("stats response changed: %s", got)
	}
}

func TestProjectInspectResponseRejectsMalformedJSON(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/app/json", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body:       io.NopCloser(strings.NewReader(`{"State":`)),
	}
	if err := projectInspectResponse(resp); err == nil {
		t.Fatal("malformed inspect JSON must fail closed")
	}
}

func TestAllowed(t *testing.T) {
	tests := []struct {
		name    string
		method  string
		rawURL  string
		allowed bool
	}{
		{"ping", http.MethodGet, "/_ping", true},
		{"versioned head", http.MethodHead, "/v1.45/version", true},
		{"container list query", http.MethodGet, "/containers/json?all=1", true},
		{"container inspect", http.MethodGet, "/v1.45/containers/abc_123/json", true},
		{"container stats", http.MethodGet, "/containers/app-1/stats?stream=0", true},
		{"events filters", http.MethodGet, `/events?filters=%7B%22type%22%3A%5B%22container%22%5D%7D`, true},
		{"write method", http.MethodPost, "/containers/create", false},
		{"container logs", http.MethodGet, "/containers/app/logs", false},
		{"exec", http.MethodGet, "/containers/app/exec", false},
		{"images", http.MethodGet, "/images/json", false},
		{"trailing slash", http.MethodGet, "/containers/app/stats/", false},
		{"malformed version", http.MethodGet, "/v1.45evil/containers/json", false},
		{"encoded path", http.MethodGet, "/containers/%2e%2e/json", false},
	}
	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			if got := allowed(tc.method, tc.rawURL); got != tc.allowed {
				t.Fatalf("allowed(%q, %q)=%v, want %v", tc.method, tc.rawURL, got, tc.allowed)
			}
		})
	}
}
