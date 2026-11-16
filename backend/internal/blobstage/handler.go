package blobstage

import (
	"io"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// Handler mounts the staged-upload routes under /api/sync, so they sit behind
// RAVEN_API_TOKEN and the X-Raven-Crypto gate like every sync route:
//
//	PUT    /sync/staged-blobs/{id}?key=<live key>   stage RVB1 bytes (repeatable while staged)
//	GET    /sync/staged-blobs/{id}                   state, for resuming after a crash
//	POST   /sync/staged-blobs/{id}/commit            swap in over the live key (repeatable)
//	DELETE /sync/staged-blobs/{id}/old               drop the old ciphertext after confirmBlob
//	DELETE /sync/staged-blobs/{id}                   abort an uncommitted stage
type Handler struct {
	svc *Service
}

func NewHandler(svc *Service) *Handler { return &Handler{svc: svc} }

func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Put("/sync/staged-blobs/{id}", shared.Handler(h.put))
	r.Get("/sync/staged-blobs/{id}", shared.Handler(h.get))
	r.Post("/sync/staged-blobs/{id}/commit", shared.Handler(h.commit))
	r.Delete("/sync/staged-blobs/{id}/old", shared.Handler(h.finish))
	r.Delete("/sync/staged-blobs/{id}", shared.Handler(h.abort))
}

func (h *Handler) put(w http.ResponseWriter, r *http.Request) error {
	key := r.URL.Query().Get("key")
	if key == "" {
		return shared.Validation("key (the live blob key) is required")
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<20))
	if err != nil {
		return shared.Validation("could not read blob body (64 MB max)")
	}
	if len(data) == 0 {
		return shared.Validation("blob body is empty")
	}
	st, err := h.svc.Put(r.Context(), chi.URLParam(r, "id"), key, data)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, st)
}

func (h *Handler) get(w http.ResponseWriter, r *http.Request) error {
	st, err := h.svc.Get(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, st)
}

func (h *Handler) commit(w http.ResponseWriter, r *http.Request) error {
	st, err := h.svc.Commit(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, st)
}

func (h *Handler) finish(w http.ResponseWriter, r *http.Request) error {
	st, err := h.svc.Finish(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, st)
}

func (h *Handler) abort(w http.ResponseWriter, r *http.Request) error {
	st, err := h.svc.Abort(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, st)
}
