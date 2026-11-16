package hnotes

import (
	"encoding/json"
	"io"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/shared"
)

// SyncHandler wires the device-sync HTTP routes: raw blob PUTs (no DB
// writes), the manifest push, and the hydration snapshot.
type SyncHandler struct {
	sync    SyncService
	storage Storage
}

func NewSyncHandler(sync SyncService, storage Storage) *SyncHandler {
	return &SyncHandler{sync: sync, storage: storage}
}

func (h *SyncHandler) RegisterRoutes(r chi.Router) {
	// Static "sync" segments win over the {id} params of the CRUD routes in
	// chi's trie, so these coexist with GET /hnotes/{id} etc.
	r.Post("/hnotes/sync/push", shared.Handler(h.push))
	r.Get("/hnotes/sync/snapshot", shared.Handler(h.snapshot))
	r.Get("/hnotes/sync/pull", shared.Handler(h.pull))
	r.Put("/hnotes/{id}/pages/{pageId}/blobs/{kind}", shared.Handler(h.putBlob))
	r.Put("/hnotes/{id}/pages/{pageId}/blobs/images/{imageId}", shared.Handler(h.putImageBlob))
}

var blobKinds = map[string]struct {
	key         func(hnoteID, pageID string) string
	contentType string
}{
	"drawing":    {drawingKey, "application/octet-stream"},
	"preview":    {previewKey, "image/png"},
	"background": {backgroundKey, "image/png"},
}

// putBlob stores raw drawing/preview/background bytes at the canonical MinIO
// key. Deliberately no DB reads or writes: rows may not exist yet — the
// manifest push that references these blobs comes after all uploads succeed.
func (h *SyncHandler) putBlob(w http.ResponseWriter, r *http.Request) error {
	kind, ok := blobKinds[chi.URLParam(r, "kind")]
	if !ok {
		return shared.Validation("kind must be drawing, preview, or background")
	}
	data, err := readBlobBody(w, r)
	if err != nil {
		return err
	}
	if err := keyset.FromContext(r.Context()).CheckBlob(data); err != nil {
		return err
	}
	key := kind.key(chi.URLParam(r, "id"), chi.URLParam(r, "pageId"))
	if err := h.storage.PutObject(r.Context(), key, data, kind.contentType); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"key": key})
}

func (h *SyncHandler) putImageBlob(w http.ResponseWriter, r *http.Request) error {
	data, err := readBlobBody(w, r)
	if err != nil {
		return err
	}
	if err := keyset.FromContext(r.Context()).CheckBlob(data); err != nil {
		return err
	}
	key := pageImageKey(chi.URLParam(r, "id"), chi.URLParam(r, "pageId"), chi.URLParam(r, "imageId"))
	if err := h.storage.PutObject(r.Context(), key, data, "image/png"); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"key": key})
}

// readBlobBody reads a raw request body, capped at 64 MB (matches the PDF
// import limit — the largest blobs are PKDrawings and PDF page backgrounds).
func readBlobBody(w http.ResponseWriter, r *http.Request) ([]byte, error) {
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<20))
	if err != nil {
		return nil, shared.Validation("could not read blob body (64 MB max)")
	}
	if len(data) == 0 {
		return nil, shared.Validation("blob body is empty")
	}
	return data, nil
}

func (h *SyncHandler) push(w http.ResponseWriter, r *http.Request) error {
	var req SyncPushRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		return shared.Validation("invalid JSON body")
	}
	mode, err := keyset.ParseReencrypt(r)
	if err != nil {
		return err
	}
	resp, err := h.sync.Push(r.Context(), req, SyncPushOptions{Reencrypt: mode == keyset.ReencryptForward, Rollback: mode == keyset.ReencryptRollback})
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *SyncHandler) snapshot(w http.ResponseWriter, r *http.Request) error {
	resp, err := h.sync.Snapshot(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *SyncHandler) pull(w http.ResponseWriter, r *http.Request) error {
	var since time.Time
	if raw := r.URL.Query().Get("since"); raw != "" {
		t, err := time.Parse(time.RFC3339Nano, raw)
		if err != nil {
			return shared.Validation("since must be an RFC3339 timestamp")
		}
		since = t
	}
	resp, err := h.sync.PullDelta(r.Context(), since)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}
