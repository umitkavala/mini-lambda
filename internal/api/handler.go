// Package api serves the control API over HTTP.
package api

import (
	"encoding/json"
	"log/slog"
	"net/http"

	"github.com/umitkavala/mini-lambda/internal/domain"
)

// NewHandler returns the control API.
func NewHandler(build domain.BuildInfo) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /health", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, map[string]string{"status": "ok"})
	})
	mux.HandleFunc("GET /version", func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, build)
	})
	return mux
}

func writeJSON(w http.ResponseWriter, body any) {
	w.Header().Set("Content-Type", "application/json")
	if err := json.NewEncoder(w).Encode(body); err != nil {
		slog.Error("write response", "error", err)
	}
}
