package connections

import (
	"encoding/json"
	"net/http"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// Handler wires HTTP routes to the connections service.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts all connection routes onto the given router.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/connections", shared.Handler(h.list))
	r.Delete("/connections/{id}", shared.Handler(h.delete))
	// WAB-217: Linear accounts + issue lookup for links pasted into notes.
	r.Post("/connections/linear", shared.Handler(h.linearConnect))
	r.Get("/connections/linear/issues/{identifier}", shared.Handler(h.linearIssue))
}

func (h *Handler) list(w http.ResponseWriter, r *http.Request) error {
	conns, err := h.svc.List(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteList(w, conns)
}

func (h *Handler) delete(w http.ResponseWriter, r *http.Request) error {
	id, err := h.svc.Delete(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"id": id})
}

func (h *Handler) linearConnect(w http.ResponseWriter, r *http.Request) error {
	var body struct {
		APIKey string `json:"apiKey"`
	}
	if err := json.NewDecoder(r.Body).Decode(&body); err != nil || strings.TrimSpace(body.APIKey) == "" {
		return shared.Validation("apiKey is required")
	}
	conn, err := h.svc.ConnectLinear(r.Context(), body.APIKey)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusCreated, conn)
}

func (h *Handler) linearIssue(w http.ResponseWriter, r *http.Request) error {
	issue, err := h.svc.LookupLinearIssue(r.Context(), chi.URLParam(r, "identifier"), r.URL.Query().Get("workspace"))
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, issue)
}
