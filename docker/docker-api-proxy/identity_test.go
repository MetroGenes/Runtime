package main

import (
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

func TestContainerNameReplacementCannotBypassOptIn(t *testing.T) {
	for _, endpoint := range []string{"json", "stats?stream=0"} {
		t.Run(endpoint, func(t *testing.T) {
			id := strings.Repeat("a", 64)
			token := strings.Repeat("t", minimumDockerTokenLength)
			calls := 0
			transport := roundTripFunc(func(req *http.Request) (*http.Response, error) {
				calls++
				body := `{}`
				if calls == 1 {
					if req.URL.Path != "/containers/reused-name/json" {
						t.Fatalf("unexpected authorization request: %s", req.URL)
					}
					body = `{"Id":"` + id + `","Config":{"Labels":{"io.metrogenes.runtime.monitor":"true"}}}`
				} else if got, want := req.URL.RequestURI(), "/v1.45/containers/"+id+"/"+endpoint; got != want {
					// At this point reused-name may belong to a private container.
					t.Fatalf("forwarded %q instead of verified identity %q", got, want)
				}
				return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header),
					Body: io.NopCloser(strings.NewReader(body)), Request: req}, nil
			})
			req := httptest.NewRequest(http.MethodGet, "http://proxy/v1.45/containers/reused-name/"+endpoint, nil)
			req.Header.Set("Authorization", "Bearer "+token)
			w := httptest.NewRecorder()
			newHandler(transport, token, monitorLabelDefault).ServeHTTP(w, req)
			if w.Code != http.StatusOK || calls != 2 {
				t.Fatalf("status=%d calls=%d body=%s", w.Code, calls, w.Body.String())
			}
		})
	}
}

func TestInvalidResolvedContainerIDFailsClosed(t *testing.T) {
	for _, id := range []string{"", "short-id", "../private", strings.Repeat("A", 64)} {
		t.Run(id, func(t *testing.T) {
			calls := 0
			token := strings.Repeat("t", minimumDockerTokenLength)
			transport := roundTripFunc(func(req *http.Request) (*http.Response, error) {
				calls++
				body := `{"Id":"` + id + `","Config":{"Labels":{"io.metrogenes.runtime.monitor":"true"}}}`
				return &http.Response{StatusCode: http.StatusOK, Header: make(http.Header),
					Body: io.NopCloser(strings.NewReader(body)), Request: req}, nil
			})
			req := httptest.NewRequest(http.MethodGet, "http://proxy/containers/app/stats?stream=0", nil)
			req.Header.Set("Authorization", "Bearer "+token)
			w := httptest.NewRecorder()
			newHandler(transport, token, monitorLabelDefault).ServeHTTP(w, req)
			if w.Code != http.StatusBadGateway || calls != 1 {
				t.Fatalf("status=%d calls=%d", w.Code, calls)
			}
		})
	}
}
