package share

import (
	"errors"
	"log/slog"
	"net/http"
	"net/url"
	"strconv"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// Handler serves the public, read-only web view of a note. It is the only part
// of the server that answers with HTML rather than the JSON envelope, so it
// mounts outside /api and renders its errors as pages too.
type Handler struct {
	svc Service
}

func NewHandler(svc Service) *Handler {
	return &Handler{svc: svc}
}

// RegisterRoutes mounts the share routes onto the given (root) router. These
// are the routes of the public door: a note is served at /<id> and nothing
// else is guessable from the path.
func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/{id}", h.note)
	r.Get(LegacyNotePath+"/{id}", h.legacyNote)
	r.Get(GraphPath, h.graph)
	r.Get(GraphPath+"/{id}", h.subgraph)
}

// legacyNote moves a pre-split link, /share/note/<id>, to /<id>.
func (h *Handler) legacyNote(w http.ResponseWriter, r *http.Request) {
	http.Redirect(w, r, NotePath(url.PathEscape(chi.URLParam(r, "id"))), http.StatusMovedPermanently)
}

func (h *Handler) note(w http.ResponseWriter, r *http.Request) {
	page, err := h.svc.NotePage(r.Context(), chi.URLParam(r, "id"))
	if err != nil {
		writePage(w, errorStatus(err), errorPage(err))
		return
	}
	writePage(w, http.StatusOK, page)
}

func (h *Handler) graph(w http.ResponseWriter, r *http.Request) {
	page, err := h.svc.GraphPage(r.Context())
	if err != nil {
		writePage(w, errorStatus(err), errorPage(err))
		return
	}
	writePage(w, http.StatusOK, page)
}

// subgraph serves one note's local graph. `?depth=N` (1–5, default 1) is the
// desktop Depth slider; anything else falls back to the default.
func (h *Handler) subgraph(w http.ResponseWriter, r *http.Request) {
	depth, _ := strconv.Atoi(r.URL.Query().Get("depth"))
	page, err := h.svc.SubgraphPage(r.Context(), chi.URLParam(r, "id"), ClampSubgraphDepth(depth))
	if err != nil {
		writePage(w, errorStatus(err), errorPage(err))
		return
	}
	writePage(w, http.StatusOK, page)
}

func errorStatus(err error) int {
	var appErr *shared.AppError
	if errors.As(err, &appErr) {
		// A malformed id in a pasted link is a dead link, not a bad request.
		if appErr.Status == http.StatusBadRequest {
			return http.StatusNotFound
		}
		return appErr.Status
	}
	slog.Error("share page error", "err", err)
	return http.StatusInternalServerError
}

func writePage(w http.ResponseWriter, status int, page string) {
	w.Header().Set("Content-Type", "text/html; charset=utf-8")
	// Shared links are read live; a stale copy would show edits that were
	// already synced away.
	w.Header().Set("Cache-Control", "no-cache")
	w.Header().Set("X-Robots-Tag", "noindex, nofollow")
	w.WriteHeader(status)
	if _, err := w.Write([]byte(page)); err != nil {
		slog.Error("share page write failed", "err", err)
	}
}

func errorPage(err error) string {
	message := "this note could not be loaded."
	var appErr *shared.AppError
	if errors.As(err, &appErr) && appErr.Status != http.StatusInternalServerError {
		message = "this note is not available. the link may be wrong, or the note may have been deleted."
	}
	return "<!doctype html>\n<html lang=\"en\">\n<head>" +
		`<meta charset="utf-8" /><meta name="viewport" content="width=device-width, initial-scale=1" />` +
		`<meta name="robots" content="noindex, nofollow" /><title>note not available</title>` +
		"<style>" + pageCSS + "</style></head>\n<body>" +
		`<div class="share-navigation"><span class="share-badge">read-only</span>` +
		`<span class="share-breadcrumb">note not available</span><span class="share-badge">raven</span></div>` +
		`<div class="share-scroll"><h1 class="share-title">note not available</h1>` +
		`<main><p class="share-empty">` + escape(message) + "</p></main></div>" +
		"</body>\n</html>"
}
