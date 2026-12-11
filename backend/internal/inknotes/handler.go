package inknotes

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"strconv"

	"github.com/aws/aws-sdk-go-v2/service/s3/types"
	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the object store (shared.Storage).
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	GetObject(ctx context.Context, key string) (data []byte, contentType string, err error)
}

// Handler wires the ink notebooks' HTTP routes under /api/inknotes. Every route is under /api, so the
// bearer token (shared.RequireAPIToken) guards all of them, the blob reads too (none is a public path).
type Handler struct {
	svc     Service
	storage Storage
}

func NewHandler(svc Service, storage Storage) *Handler { return &Handler{svc: svc, storage: storage} }

func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Post("/inknotes/sync/push", shared.Handler(h.push))
	r.Get("/inknotes/sync/pull", shared.Handler(h.pull))
	r.Get("/inknotes/sync/snapshot", shared.Handler(h.snapshot))
	// manifest and cover have no name; page and asset are named by their UUID / SHA-256.
	r.Put("/inknotes/{id}/blobs/{kind}", shared.Handler(h.putBlob))
	r.Put("/inknotes/{id}/blobs/{kind}/{name}", shared.Handler(h.putBlob))
	r.Get("/inknotes/{id}/blobs/{kind}", shared.Handler(h.getBlob))
	r.Get("/inknotes/{id}/blobs/{kind}/{name}", shared.Handler(h.getBlob))
}

func (h *Handler) push(w http.ResponseWriter, r *http.Request) error {
	var req PushRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<20)).Decode(&req); err != nil {
		return shared.Validation("invalid JSON body")
	}
	resp, err := h.svc.Push(r.Context(), req)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *Handler) pull(w http.ResponseWriter, r *http.Request) error {
	var since int64
	if raw := r.URL.Query().Get("since"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n < 0 {
			return shared.Validation("since must be a revision number")
		}
		since = n
	}
	resp, err := h.svc.Pull(r.Context(), since)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *Handler) snapshot(w http.ResponseWriter, r *http.Request) error {
	resp, err := h.svc.Snapshot(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

// maxBlob matches ravenh's blob limit: the largest blobs are PDFs.
const maxBlob = 64 << 20

func (h *Handler) putBlob(w http.ResponseWriter, r *http.Request) error {
	key, contentType, err := BlobKey(chi.URLParam(r, "id"), chi.URLParam(r, "kind"), chi.URLParam(r, "name"))
	if err != nil {
		return err
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBlob))
	if err != nil {
		return shared.Validation("could not read blob body (64 MB max)")
	}
	if len(data) == 0 {
		return shared.Validation("blob body is empty")
	}
	// Deliberately no database access: the row may not exist yet (blobs first, then the metadata push).
	if err := h.storage.PutObject(r.Context(), key, data, contentType); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"key": key})
}

func (h *Handler) getBlob(w http.ResponseWriter, r *http.Request) error {
	key, _, err := BlobKey(chi.URLParam(r, "id"), chi.URLParam(r, "kind"), chi.URLParam(r, "name"))
	if err != nil {
		return err
	}
	data, contentType, err := h.storage.GetObject(r.Context(), key)
	if err != nil {
		var missing *types.NoSuchKey
		if errors.As(err, &missing) {
			return shared.NotFound("blob not found")
		}
		return err
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Content-Length", strconv.Itoa(len(data)))
	w.Header().Set("Cache-Control", "private, no-cache")
	_, err = w.Write(data)
	return err
}
