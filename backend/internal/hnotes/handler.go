package hnotes

import (
	"encoding/json"
	"io"
	"net/http"
	"strconv"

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
	// Blob proxies: stream MinIO objects through the API so clients never need a
	// public bucket or a reachable MinIO host (mirrors the files feature).
	r.Get("/hnotes/{id}/preview", shared.Handler(h.servePreview))
	r.Get("/hnotes/{id}/pages/{pageId}/blobs/{kind}", shared.Handler(h.serveBlob))
	r.Get("/hnotes/{id}/pages/{pageId}/blobs/images/{imageId}", shared.Handler(h.serveImage))
	r.Get("/hnotes/{id}/pages", shared.Handler(h.listPages))
	r.Post("/hnotes/{id}/pages", shared.Handler(h.createPage))
	r.Delete("/hnotes/{id}/pages/{pageId}", shared.Handler(h.deletePage))
	r.Put("/hnotes/{id}/pages/{pageId}/drawing", shared.Handler(h.uploadPageDrawing))
	r.Post("/hnotes/{id}/import-pdf", shared.Handler(h.importPDF))
	r.Post("/hnotes/{id}/pages/{pageId}/images", shared.Handler(h.createPageImage))
	r.Patch("/hnotes/{id}/pages/{pageId}/images/{imageId}", shared.Handler(h.updatePageImage))
	r.Delete("/hnotes/{id}/pages/{pageId}/images/{imageId}", shared.Handler(h.deletePageImage))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	hnotes, err := h.svc.List(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteList(w, hnotes)
}

// writeBlob streams raw object bytes to the client with a short private cache
// (matches files.serveContent). Objects are content-addressed and immutable.
func writeBlob(w http.ResponseWriter, data []byte, contentType string) error {
	if contentType == "" {
		contentType = "application/octet-stream"
	}
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "private, max-age=300")
	_, err := w.Write(data)
	return err
}

func (h *Handler) servePreview(w http.ResponseWriter, r *http.Request) error {
	data, ct, err := h.svc.CoverPreviewBytes(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return writeBlob(w, data, ct)
}

func (h *Handler) serveBlob(w http.ResponseWriter, r *http.Request) error {
	data, ct, err := h.svc.PageBlobBytes(
		r.Context(),
		chi.URLParam(r, "id"),
		chi.URLParam(r, "pageId"),
		chi.URLParam(r, "kind"),
	)
	if err != nil {
		return err
	}
	return writeBlob(w, data, ct)
}

func (h *Handler) serveImage(w http.ResponseWriter, r *http.Request) error {
	data, ct, err := h.svc.PageImageBytes(
		r.Context(),
		chi.URLParam(r, "id"),
		chi.URLParam(r, "pageId"),
		chi.URLParam(r, "imageId"),
	)
	if err != nil {
		return err
	}
	return writeBlob(w, data, ct)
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

func (h *Handler) listPages(w http.ResponseWriter, r *http.Request) error {
	pages, err := h.svc.ListPages(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteList(w, pages)
}

func (h *Handler) createPage(w http.ResponseWriter, r *http.Request) error {
	page, err := h.svc.CreatePage(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, page)
}

func (h *Handler) deletePage(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	pageID := chi.URLParam(r, "pageId")
	if err := h.svc.DeletePage(r.Context(), id, pageID); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": pageID})
}

func (h *Handler) uploadPageDrawing(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	pageID := chi.URLParam(r, "pageId")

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

	page, err := h.svc.UploadPageDrawing(r.Context(), id, pageID, drawingData, previewData)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, page)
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

func (h *Handler) importPDF(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")

	// PDFs can be larger than the 32 MB drawing limit — allow up to 64 MB.
	if err := r.ParseMultipartForm(64 << 20); err != nil {
		return shared.Validation("could not parse multipart form")
	}

	pdfData, err := readFormFile(r, "pdf")
	if err != nil {
		return shared.Validation("pdf file is required")
	}

	pages, err := h.svc.ImportPDF(r.Context(), id, pdfData)
	if err != nil {
		return err
	}
	return shared.WriteList(w, pages)
}

func (h *Handler) createPageImage(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	pageID := chi.URLParam(r, "pageId")

	if err := r.ParseMultipartForm(32 << 20); err != nil {
		return shared.Validation("could not parse multipart form")
	}

	imageData, err := readFormFile(r, "image")
	if err != nil {
		return shared.Validation("image file is required")
	}

	x, err := strconv.ParseFloat(r.FormValue("x"), 64)
	if err != nil {
		return shared.Validation("x is required and must be a number")
	}
	y, err := strconv.ParseFloat(r.FormValue("y"), 64)
	if err != nil {
		return shared.Validation("y is required and must be a number")
	}
	width, err := strconv.ParseFloat(r.FormValue("width"), 64)
	if err != nil {
		return shared.Validation("width is required and must be a number")
	}
	height, err := strconv.ParseFloat(r.FormValue("height"), 64)
	if err != nil {
		return shared.Validation("height is required and must be a number")
	}
	rotation := 0.0
	if raw := r.FormValue("rotation"); raw != "" {
		rotation, err = strconv.ParseFloat(raw, 64)
		if err != nil {
			return shared.Validation("rotation must be a number")
		}
	}

	image, err := h.svc.AddPageImage(r.Context(), id, pageID, imageData, x, y, width, height, rotation)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, image)
}

func (h *Handler) updatePageImage(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	pageID := chi.URLParam(r, "pageId")
	imageID := chi.URLParam(r, "imageId")

	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}

	image, err := h.svc.UpdatePageImage(r.Context(), id, pageID, imageID, body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, image)
}

func (h *Handler) deletePageImage(w http.ResponseWriter, r *http.Request) error {
	id := chi.URLParam(r, "id")
	pageID := chi.URLParam(r, "pageId")
	imageID := chi.URLParam(r, "imageId")

	if err := h.svc.DeletePageImage(r.Context(), id, pageID, imageID); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": imageID})
}
