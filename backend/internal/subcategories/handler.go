package subcategories

import (
	"encoding/json"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires HTTP routes to the subcategories service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all subcategory routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/subcategories", shared.Handler(h.list))
	r.Post("/subcategories", shared.Handler(h.create))
	r.Get("/subcategories/{id}", shared.Handler(h.getByID))
	r.Patch("/subcategories/{id}", shared.Handler(h.update))
	r.Delete("/subcategories/{id}", shared.Handler(h.delete))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	subs, err := h.svc.List(r.Context(), r.URL.Query().Get("category_id"))
	if err != nil {
		return err
	}
	return shared.WriteList(w, subs)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	sub, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, sub)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	sub, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, sub)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	sub, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, sub)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}
