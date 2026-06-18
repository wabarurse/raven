package links

import (
	"encoding/json"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/twozero2/internal/shared"
)

// Handler wires HTTP routes to the links service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all link routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/links", shared.Handler(h.list))
	r.Post("/links", shared.Handler(h.create))
	r.Delete("/links/{id}", shared.Handler(h.delete))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	q := r.URL.Query()
	entityType := q.Get("entity_type")
	entityID := q.Get("entity_id")

	var (
		list []LinkDTO
		err  error
	)
	if entityType != "" && entityID != "" {
		list, err = h.svc.ListForEntity(r.Context(), entityType, entityID)
	} else {
		list, err = h.svc.ListAll(r.Context())
	}
	if err != nil {
		return err
	}
	return shared.WriteList(w, list)
}

func (h *Handler) create(w http.ResponseWriter, r *http.Request) error {
	var body map[string]json.RawMessage
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
		return shared.Validation("invalid JSON body")
	}
	link, err := h.svc.Create(r.Context(), body)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, link)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}
