package main

import (
	"net/http"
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
