package sync

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/files"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires the generic delta-sync routes for notes and files.
type Handler struct {
	svc     Service
	storage Storage
}

func NewHandler(svc Service, storage Storage) *Handler {
	return &Handler{svc: svc, storage: storage}
}

func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/sync/pull", shared.Handler(h.pull))
	r.Post("/sync/push", shared.Handler(h.push))
	// Client-authored file bytes, uploaded before the metadata push (blobs-first,
	// same discipline as the hnote blob PUTs). No DB write here.
	r.Put("/sync/files/{id}/blob", shared.Handler(h.putFileBlob))
}

func (h *Handler) pull(w http.ResponseWriter, r *http.Request) error {
	var since time.Time // zero => full hydration
	if raw := r.URL.Query().Get("since"); raw != "" {
		t, err := time.Parse(time.RFC3339Nano, raw)
		if err != nil {
			return shared.Validation("since must be an RFC3339 timestamp")
		}
		since = t
	}
	var cursor []int64
	if raw := r.URL.Query().Get("cursor"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n < 0 {
			return shared.Validation("cursor must be a nonnegative revision")
		}
		cursor = []int64{n}
	}
	resp, err := h.svc.Pull(r.Context(), since, cursor...)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *Handler) push(w http.ResponseWriter, r *http.Request) error {
	var req PushRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		return shared.Validation("invalid JSON body")
	}
	resp, err := h.svc.Push(r.Context(), req)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

// putFileBlob stores raw file bytes at the canonical key files/{id}/original.{ext}
// and, for PDFs, renders + stores the thumbnail. Query params: ext, mime.
func (h *Handler) putFileBlob(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	ext := r.URL.Query().Get("ext")
	mime := r.URL.Query().Get("mime")
	if mime == "" {
		mime = "application/octet-stream"
	}

	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<20))
	if err != nil {
		return shared.Validation("could not read blob body (64 MB max)")
	}
	if len(data) == 0 {
		return shared.Validation("blob body is empty")
	}

	key := fileStorageKey(id, ext)
	if err := h.storage.PutObject(r.Context(), key, data, mime); err != nil {
		return err
	}

	resp := map[string]any{"key": key, "hasThumbnail": false}
	if mime == "application/pdf" {
		thumb, terr := files.GenerateThumbnail(r.Context(), data)
		if terr == nil {
			if perr := h.storage.PutObject(r.Context(), fileThumbnailKey(id), thumb, "image/png"); perr == nil {
				resp["hasThumbnail"] = true
			}
		}
	}
	return shared.WriteData(w, http.StatusOK, resp)
}
