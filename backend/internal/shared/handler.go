package shared

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
)

// HandlerFunc is an http.HandlerFunc that can return an error.
// Returning a *AppError writes the appropriate HTTP status + JSON error body.
// Any other error logs it and writes a generic 500.
type HandlerFunc func(http.ResponseWriter, *http.Request) error

// Handler wraps a HandlerFunc into a standard http.HandlerFunc.
func Handler(fn HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if err := fn(w, r); err != nil {
			var appErr *AppError
			if errors.As(err, &appErr) {
				writeJSON(w, appErr.Status, appErr)
			} else {
				slog.Error("unhandled error", "err", err)
				writeJSON(w, http.StatusInternalServerError, InternalError("an unexpected error occurred"))
			}
		}
	}
}

// WriteData writes a successful single-object response envelope.
func WriteData(w http.ResponseWriter, status int, data any) error {
	return writeJSON(w, status, map[string]any{"data": data})
}

// WriteList writes a successful list response envelope.
func WriteList(w http.ResponseWriter, data any) error {
	return writeJSON(w, http.StatusOK, map[string]any{"data": data})
}

func writeJSON(w http.ResponseWriter, status int, v any) error {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	return json.NewEncoder(w).Encode(v)
}
