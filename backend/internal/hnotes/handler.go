package hnotes

import (
	"encoding/json"
	"io"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires HTTP routes to the hnotes service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all hnote routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/hnotes", shared.Handler(h.list))
	r.Post("/hnotes", shared.Handler(h.create))
	r.Get("/hnotes/{id}", shared.Handler(h.getByID))
	r.Patch("/hnotes/{id}", shared.Handler(h.update))
	r.Delete("/hnotes/{id}", shared.Handler(h.delete))
	r.Put("/hnotes/{id}/drawing", shared.Handler(h.uploadDrawing))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	hnotes, err := h.svc.List(r.Context(), r.URL.Query().Get("category_id"))
	if err != nil {
		return err
	}
	return shared.WriteList(w, hnotes)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		body = map[string]json.RawMessage{}
	}
	hnote, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, hnote)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	hnote, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, hnote)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	hnote, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, hnote)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}

func (h *Handler) uploadDrawing(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")

	// Limit total multipart body to 32 MB.
	if err := r.ParseMultipartForm(32 << 20); err != nil {
		return shared.Validation("could not parse multipart form")
	}

	drawingData, err := readFormFile(r, "drawing")
	if err != nil {
		return shared.Validation("drawing file is required")
	}

	previewData, err := readFormFile(r, "preview")
	if err != nil {
		return shared.Validation("preview file is required")
	}

	hnote, err := h.svc.UploadDrawing(r.Context(), id, drawingData, previewData)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, hnote)
}

// readFormFile reads the entire contents of a named multipart file field.
func readFormFile(r *http.Request, field string) ([]byte, error) {
	f, _, err := r.FormFile(field)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	return io.ReadAll(f)
}
