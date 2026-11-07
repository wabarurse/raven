package connections

import (
	"encoding/json"
	"log/slog"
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
	r.Get("/connections/google/start", shared.Handler(h.googleStart))
	r.Get("/connections/google/callback", shared.Handler(h.googleCallback))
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

// googleStart mints the consent URL. A browser navigation gets a 302; a client
// asking for JSON (`Accept: application/json`) gets `{"data":{"url":…}}` and
// opens it itself — the only way to reach this route with the api token, since
// window.open cannot attach a header.
func (h *Handler) googleStart(w http.ResponseWriter, r *http.Request) error {
	url, err := h.svc.GoogleAuthURL(r.Context())
	if err != nil {
		return err
	}
	if strings.Contains(r.Header.Get("Accept"), "application/json") {
		return shared.WriteData(w, http.StatusOK, map[string]string{"url": url})
	}
	http.Redirect(w, r, url, http.StatusFound)
	return nil
}

func (h *Handler) googleCallback(w http.ResponseWriter, r *http.Request) error {
	code := r.URL.Query().Get("code")
	state := r.URL.Query().Get("state")

	if err := h.svc.HandleGoogleCallback(r.Context(), code, state); err != nil {
		slog.Error("google oauth callback failed", "err", err)
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(callbackErrorHTML))
		return nil
	}

	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write([]byte(callbackSuccessHTML))
	return nil
}

// googleConnectedDeepLink is the desktop app's custom-scheme URL (WAB-179). The
// success page tries to hand the user straight back to raven with it; when
// nothing handles the scheme (unsigned dev build, mobile) the browser simply
// stays on the page and the text below remains the fallback.
const googleConnectedDeepLink = "twozero://connected/google"

const callbackSuccessHTML = `<!DOCTYPE html>
<html><head><title>connected</title></head>
<body style="font-family: system-ui; text-align: center; padding-top: 4rem;">
<h2>google connected</h2>
<p>you can close this tab and return to raven.</p>
<script>
// Redirect back to the desktop app; if the twozero:// scheme is not handled
// the browser stays here and the text above tells the user what to do.
try { window.location.replace('` + googleConnectedDeepLink + `'); } catch (e) {}
</script>
</body></html>`

const callbackErrorHTML = `<!DOCTYPE html>
<html><head><title>connection failed</title></head>
<body style="font-family: system-ui; text-align: center; padding-top: 4rem;">
<h2>connection failed</h2>
<p>something went wrong connecting your google account. close this tab and try again from raven.</p>
</body></html>`
