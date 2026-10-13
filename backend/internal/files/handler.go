package files

import (
	"bytes"
	"io"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// maxUploadBytes caps the multipart form size, consistent with hnotes' drawing upload.
const maxUploadBytes = 32 << 20

// Handler wires HTTP routes to the files service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all file routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/files", shared.Handler(h.list))
	r.Post("/files", shared.Handler(h.create))
	r.Get("/files/{id}", shared.Handler(h.getByID))
	r.Get("/files/{id}/content", shared.Handler(h.serveContent))
	r.Get("/files/{id}/thumbnail", shared.Handler(h.serveThumbnail))
	r.Delete("/files/{id}", shared.Handler(h.delete))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	files, err := h.svc.List(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteList(w, files)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	if err := r.ParseMultipartForm(maxUploadBytes); err != nil {
		return shared.Validation("could not parse multipart form")
	}

	file, header, err := r.FormFile("file")
	if err != nil {
		return shared.Validation("file is required")
	}
	defer file.Close()

	data, err := io.ReadAll(file)
	if err != nil {
		return shared.Validation("could not read uploaded file")
	}

	name := r.FormValue("name")
	if name == "" {
		name = header.Filename
	}

	mimeType := r.FormValue("mime_type")
	if mimeType == "" {
		mimeType = header.Header.Get("Content-Type")
	}
	if mimeType == "" {
		sniffLen := 512
		if len(data) < sniffLen {
			sniffLen = len(data)
		}
		mimeType = http.DetectContentType(data[:sniffLen])
	}

	isPinned := r.FormValue("is_pinned") == "true"

	f, err := h.svc.Create(r.Context(), name, isPinned, data, mimeType)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, f)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	f, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, f)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}

func (h *Handler) serveContent(w http.ResponseWriter, r *http.Request) error {
	data, ct, err := h.svc.ContentBytes(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	w.Header().Set("Content-Type", ct)
	w.Header().Set("Cache-Control", "private, max-age=300")
	http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	return nil
}

func (h *Handler) serveThumbnail(w http.ResponseWriter, r *http.Request) error {
	data, err := h.svc.ThumbnailBytes(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	w.Header().Set("Content-Type", "image/png")
	w.Header().Set("Cache-Control", "private, max-age=300")
	_, err = w.Write(data)
	return err
}
