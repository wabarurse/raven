package categories

import (
	"encoding/json"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires HTTP routes to the categories service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all category routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/categories", shared.Handler(h.list))
	r.Post("/categories", shared.Handler(h.create))
	r.Get("/categories/{id}", shared.Handler(h.getByID))
	r.Patch("/categories/{id}", shared.Handler(h.update))
	r.Delete("/categories/{id}", shared.Handler(h.delete))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	cats, err := h.svc.List(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteList(w, cats)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	cat, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, cat)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	cat, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, cat)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	cat, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, cat)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}
