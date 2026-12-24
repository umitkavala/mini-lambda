package api

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/umitkavala/mini-lambda/internal/domain"
)

func TestHandler(t *testing.T) {
	h := NewHandler(domain.BuildInfo{Commit: "abc", BuildTime: "2026-01-02T03:04:05Z"})

	tests := []struct {
		method, path string
		status       int
		body         string
	}{
		{"GET", "/health", http.StatusOK, `{"status":"ok"}`},
		{"GET", "/version", http.StatusOK, `{"commit":"abc","build_time":"2026-01-02T03:04:05Z"}`},
		{"GET", "/nope", http.StatusNotFound, "404 page not found"},
		{"POST", "/health", http.StatusMethodNotAllowed, "Method Not Allowed"},
	}
	for _, tt := range tests {
		t.Run(tt.method+tt.path, func(t *testing.T) {
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, httptest.NewRequest(tt.method, tt.path, nil))

			if rec.Code != tt.status {
				t.Errorf("status = %d, want %d", rec.Code, tt.status)
			}
			if got := strings.TrimSpace(rec.Body.String()); got != tt.body {
				t.Errorf("body = %q, want %q", got, tt.body)
			}
		})
	}
}
