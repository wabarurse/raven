package events

import (
	"encoding/json"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

const dateOnlyLayout = "2006-01-02"

// Handler wires HTTP routes to the events service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all event routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/events", shared.Handler(h.list))
	r.Post("/events", shared.Handler(h.create))
	r.Get("/events/{id}", shared.Handler(h.getByID))
	r.Patch("/events/{id}", shared.Handler(h.update))
	r.Delete("/events/{id}", shared.Handler(h.delete))
}

// parseDateOnlyParam parses a ?from=/?to= YYYY-MM-DD query param, returning
// an error on malformed input rather than silently ignoring it — the date
// range is load-bearing for this list endpoint.
func parseDateOnlyParam(r *http.Request, name string) (*time.Time, error) {
	raw := r.URL.Query().Get(name)
	if raw == "" {
		return nil, nil
	}
	t, err := time.Parse(dateOnlyLayout, raw)
	if err != nil {
		return nil, shared.Validation(name + " must be in YYYY-MM-DD format")
	}
	return &t, nil
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	from, err := parseDateOnlyParam(r, "from")
	if err != nil {
		return err
	}
	to, err := parseDateOnlyParam(r, "to")
	if err != nil {
		return err
	}

	events, err := h.svc.List(r.Context(), from, to)
	if err != nil {
		return err
	}
	return shared.WriteList(w, events)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		body = map[string]json.RawMessage{}
	}
	event, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, event)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	event, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, event)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	event, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, event)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}
