package habits

import (
	"encoding/json"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

const dateOnlyLayout = "2006-01-02"

// Handler wires HTTP routes to the habits service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all habit routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/habits", shared.Handler(h.list))
	r.Post("/habits", shared.Handler(h.create))
	r.Get("/habits/{id}", shared.Handler(h.getByID))
	r.Patch("/habits/{id}", shared.Handler(h.update))
	r.Delete("/habits/{id}", shared.Handler(h.delete))
	r.Get("/habits/{id}/entries", shared.Handler(h.listEntries))
	r.Post("/habits/{id}/entries", shared.Handler(h.createEntry))
	r.Delete("/habits/{id}/entries/{date}", shared.Handler(h.deleteEntry))
}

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
	habits, err := h.svc.List(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteList(w, habits)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		body = map[string]json.RawMessage{}
	}
	habit, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, habit)
}

func (h *Handler) getByID(w http.ResponseWriter, r *http.Request) error {
	habit, err := h.svc.GetByID(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, habit)
}

func (h *Handler) update(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	habit, err := h.svc.Update(r.Context(), chi.URLParam(r, "id"), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, habit)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}

func (h *Handler) listEntries(w http.ResponseWriter, r *http.Request) error {
	from, err := parseDateOnlyParam(r, "from")
	if err != nil {
		return err
	}
	to, err := parseDateOnlyParam(r, "to")
	if err != nil {
		return err
	}
	entries, err := h.svc.ListEntries(r.Context(), chi.URLParam(r, "id"), from, to)
	if err != nil {
		return err
	}
	return shared.WriteList(w, entries)
}

func (h *Handler) createEntry(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		Date string `json:"date"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	entry, err := h.svc.CreateEntry(r.Context(), chi.URLParam(r, "id"), body.Date)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, entry)
}

func (h *Handler) deleteEntry(w http.ResponseWriter, r *http.Request) error {
	habitID := chi.URLParam(r, "id")
	date := chi.URLParam(r, "date")
	if err := h.svc.DeleteEntry(r.Context(), habitID, date); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"date": date})
}
