package todos

import (
	"encoding/json"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires HTTP routes to the todos service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all todo routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/todos", shared.Handler(h.list))
	r.Post("/todos", shared.Handler(h.create))
	r.Get("/todos/{id}", shared.Handler(h.getByID))
	r.Patch("/todos/{id}", shared.Handler(h.update))
	r.Delete("/todos/{id}", shared.Handler(h.delete))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	var isCompleted *bool
	if raw := r.URL.Query().Get("is_completed"); raw != "" {
		switch raw {
		case "true":
			v := true
			isCompleted = &v
		case "false":
			v := false
			isCompleted = &v
		}
	}

	todos, err := h.svc.List(r.Context(), isCompleted)
	if err != nil {
		return err
	}
	return shared.WriteList(w, todos)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		body = map[string]json.RawMessage{}
	}
	todo, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, todo)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	todo, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, todo)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	todo, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, todo)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}
