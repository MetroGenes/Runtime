package main

import (
	"bytes"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type roundTripFunc func(*http.Request) (*http.Response, error)

func (fn roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) {
	return fn(req)
}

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
		{"info", http.MethodGet, "/info", true},
		{"container list query", http.MethodGet, "/containers/json?all=1", true},
		{"container list invalid all", http.MethodGet, "/containers/json?all=yes", false},
		{"container list duplicate all", http.MethodGet, "/containers/json?all=1&all=0", false},
		{"malformed semicolon query", http.MethodGet, "/containers/json?all=1;size=1", false},
		{"container inspect", http.MethodGet, "/v1.45/containers/abc_123/json", true},
		{"container stats", http.MethodGet, "/containers/app-1/stats?stream=0", true},
		{"events filters", http.MethodGet, `/events?filters=%7B%22type%22%3A%5B%22container%22%5D%7D`, true},
		{"stats stream default rejected", http.MethodGet, "/containers/app-1/stats", false},
		{"stats stream true rejected", http.MethodGet, "/containers/app-1/stats?stream=true", false},
		{"unexpected list query", http.MethodGet, "/containers/json?size=1", false},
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

func TestBearerAuthorized(t *testing.T) {
	token := strings.Repeat("a", minimumDockerTokenLength)
	if !bearerAuthorized("Bearer "+token, token) {
		t.Fatal("matching bearer token rejected")
	}
	for _, header := range []string{"", token, "Bearer wrong", "bearer " + token} {
		if bearerAuthorized(header, token) {
			t.Fatalf("invalid authorization accepted: %q", header)
		}
	}
}

func TestHandlerRequiresAuthAndStripsCredential(t *testing.T) {
	token := strings.Repeat("a", minimumDockerTokenLength)
	var upstreamAuth string
	transport := roundTripFunc(func(req *http.Request) (*http.Response, error) {
		upstreamAuth = req.Header.Get("Authorization")
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     make(http.Header),
			Body:       io.NopCloser(strings.NewReader("OK")),
			Request:    req,
		}, nil
	})
	handler := newHandler(transport, token, monitorLabelDefault)

	unauthorized := httptest.NewRecorder()
	handler.ServeHTTP(unauthorized, httptest.NewRequest(http.MethodGet, "http://proxy/_ping", nil))
	if unauthorized.Code != http.StatusUnauthorized {
		t.Fatalf("missing token status=%d want=%d", unauthorized.Code, http.StatusUnauthorized)
	}

	req := httptest.NewRequest(http.MethodGet, "http://proxy/_ping", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	authorized := httptest.NewRecorder()
	handler.ServeHTTP(authorized, req)
	if authorized.Code != http.StatusOK {
		t.Fatalf("valid token status=%d body=%s", authorized.Code, authorized.Body.String())
	}
	if upstreamAuth != "" {
		t.Fatalf("authorization leaked upstream: %q", upstreamAuth)
	}
}

func TestHandlerRejectsNonOptInContainer(t *testing.T) {
	token := strings.Repeat("a", minimumDockerTokenLength)
	transport := roundTripFunc(func(req *http.Request) (*http.Response, error) {
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     make(http.Header),
			Body:       io.NopCloser(strings.NewReader(`{"Config":{"Labels":{"owner":"database"}}}`)),
			Request:    req,
		}, nil
	})
	handler := newHandler(transport, token, monitorLabelDefault)
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/private/json", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, req)
	if recorder.Code != http.StatusForbidden {
		t.Fatalf("non-opt-in container status=%d want=%d", recorder.Code, http.StatusForbidden)
	}
}

func TestHandlerAllowsOptInContainer(t *testing.T) {
	token := strings.Repeat("a", minimumDockerTokenLength)
	var calls int
	transport := roundTripFunc(func(req *http.Request) (*http.Response, error) {
		calls++
		if strings.HasSuffix(req.URL.Path, "/json") {
			if calls == 1 {
				return &http.Response{
					StatusCode: http.StatusOK,
					Header:     make(http.Header),
					Body:       io.NopCloser(strings.NewReader(`{"Id":"` + strings.Repeat("a", 64) + `","Config":{"Labels":{"io.metrogenes.runtime.monitor":"true"}}}`)),
					Request:    req,
				}, nil
			}
			return &http.Response{
				StatusCode: http.StatusOK,
				Header:     make(http.Header),
				Body:       io.NopCloser(strings.NewReader(`{"State":{"Status":"running"},"Config":{"Labels":{"io.metrogenes.runtime.monitor":"true"}}}`)),
				Request:    req,
			}, nil
		}
		return &http.Response{
			StatusCode: http.StatusOK,
			Header:     make(http.Header),
			Body:       io.NopCloser(strings.NewReader(`{"State":{"Status":"running"}}`)),
			Request:    req,
		}, nil
	})
	handler := newHandler(transport, token, monitorLabelDefault)
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/private/json", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	recorder := httptest.NewRecorder()
	handler.ServeHTTP(recorder, req)
	if recorder.Code != http.StatusOK {
		t.Fatalf("opt-in container status=%d body=%s", recorder.Code, recorder.Body.String())
	}
}

func TestProjectContainerListFiltersNonOptInAndLabels(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/json?all=1", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body: io.NopCloser(strings.NewReader(`[
{"Id":"keep","Names":["/app"],"Labels":{"io.metrogenes.runtime.monitor":"true","io.metrogenes.runtime.service":"app","secret":"no"},"State":"running","Status":"Up"},
{"Id":"drop","Names":["/database"],"Labels":{"password":"secret"},"State":"running","Status":"Up"}
]`)),
	}
	if err := (projector{monitorLabel: monitorLabelDefault}).modifyResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	text := string(body)
	for _, forbidden := range []string{"drop", "database", "password", "secret"} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("list projection leaked %q: %s", forbidden, text)
		}
	}
	if !strings.Contains(text, `"Id":"keep"`) {
		t.Fatalf("opt-in container missing: %s", text)
	}
}

func TestProjectStatsKeepsOnlyMonitorFields(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/app/stats?stream=0", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body: io.NopCloser(strings.NewReader(`{
"cpu_stats":{"cpu_usage":{"total_usage":12,"percpu_usage":[1,2]},"system_cpu_usage":24,"online_cpus":2},
"precpu_stats":{"cpu_usage":{"total_usage":6},"system_cpu_usage":12},
"memory_stats":{"usage":100,"limit":200,"stats":{"inactive_file":10,"cache":88}},
"networks":{"eth0":{"rx_bytes":999}},"name":"secret-name"
}`)),
	}
	if err := (projector{monitorLabel: monitorLabelDefault}).modifyResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	text := string(body)
	for _, forbidden := range []string{"percpu_usage", "networks", "secret-name", `"cache"`} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("stats projection leaked %q: %s", forbidden, text)
		}
	}
	for _, required := range []string{`"total_usage":12`, `"usage":100`, `"inactive_file":10`} {
		if !strings.Contains(text, required) {
			t.Fatalf("stats projection missing %q: %s", required, text)
		}
	}
}

func TestProjectEventsFiltersContainersAndAttributes(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/events?since=0", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body: io.NopCloser(strings.NewReader(
			`{"Type":"container","Action":"die","Actor":{"ID":"private-id","Attributes":{"name":"app","io.metrogenes.runtime.monitor":"true","io.metrogenes.runtime.service":"api","secret":"do-not-leak"}},"time":10,"timeNano":11}` + "\n" +
				`{"Type":"container","Action":"start","Actor":{"Attributes":{"name":"private","io.metrogenes.runtime.monitor":"false","password":"hidden"}},"time":12}` + "\n" +
				`{"Type":"network","Action":"create","Actor":{"Attributes":{"name":"internal-network"}},"time":13}` + "\n",
		)),
	}
	if err := (projector{monitorLabel: monitorLabelDefault}).modifyResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		t.Fatal(err)
	}
	var event dockerEventProjection
	if err := json.Unmarshal(bytes.TrimSpace(body), &event); err != nil {
		t.Fatalf("projected event is not one JSON record: %v body=%s", err, body)
	}
	if event.Type != "container" || event.Action != "die" || event.Actor.Attributes["name"] != "app" {
		t.Fatalf("unexpected projected event: %+v", event)
	}
	if event.Actor.Attributes[monitorLabelDefault] != "true" || event.Actor.Attributes["io.metrogenes.runtime.service"] != "api" {
		t.Fatalf("required Runtime labels missing: %+v", event.Actor.Attributes)
	}
	text := string(body)
	for _, forbidden := range []string{"private-id", "do-not-leak", "password", "internal-network", `"private"`} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("events projection leaked %q: %s", forbidden, text)
		}
	}
}

func TestProjectInfoKeepsOnlySafeEngineFields(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "http://proxy/info", nil)
	resp := &http.Response{
		StatusCode: http.StatusOK,
		Request:    req,
		Header:     make(http.Header),
		Body: io.NopCloser(strings.NewReader(`{
"ID":"engine-id","Containers":3,"NCPU":4,"MemTotal":1000,"ServerVersion":"27",
"DockerRootDir":"/var/lib/docker","Name":"secret-host","RegistryConfig":{"auths":{"x":{}}}
}`)),
	}
	if err := (projector{monitorLabel: monitorLabelDefault}).modifyResponse(resp); err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(resp.Body)
	text := string(body)
	for _, forbidden := range []string{"DockerRootDir", "RegistryConfig", "secret-host"} {
		if strings.Contains(text, forbidden) {
			t.Fatalf("info projection leaked %q: %s", forbidden, text)
		}
	}
	for _, required := range []string{`"ID":"engine-id"`, `"Containers":3`, `"NCPU":4`} {
		if !strings.Contains(text, required) {
			t.Fatalf("info projection missing %q: %s", required, text)
		}
	}
}
