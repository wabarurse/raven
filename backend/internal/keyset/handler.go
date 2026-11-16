package keyset

import (
	"io"
	"net/http"
	"strconv"
	"strings"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// maxKeysetBytes caps a PUT body. A format-1 keyset is well under 2 KiB even
// with hundreds of vault keys.
const maxKeysetBytes = 64 << 10

// Handler serves GET/PUT /api/keyset (plan §3.2). Both sit behind the
// RAVEN_API_TOKEN bearer like every other /api route.
type Handler struct {
	store *Store
}

func NewHandler(store *Store) *Handler { return &Handler{store: store} }

func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Get("/keyset", shared.Handler(h.get))
	r.Put("/keyset", shared.Handler(h.put))
}

func etag(revision int64) string { return `"` + strconv.FormatInt(revision, 10) + `"` }

// get answers {"data": <keyset>} with ETag "<revision>", or {"data": null}
// with ETag "0" while the account has no keyset (it is plaintext).
func (h *Handler) get(w http.ResponseWriter, r *http.Request) error {
	body, revision, ok, err := h.store.Get(r.Context())
	if err != nil {
		return err
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("ETag", etag(revision))
	if !ok {
		return shared.WriteData(w, http.StatusOK, nil)
	}
	return shared.WriteData(w, http.StatusOK, body)
}

// PreconditionRequired is the 428 for a PUT without If-Match: a blind write
// could silently undo another device's rotation.
func PreconditionRequired() *shared.AppError {
	return &shared.AppError{Code: "PRECONDITION_REQUIRED", Message: `PUT /api/keyset needs If-Match: <revision> ("0" creates the first keyset)`, Status: http.StatusPreconditionRequired}
}

// parseIfMatch accepts `7`, `"7"` and `W/"7"`.
func parseIfMatch(raw string) (int64, bool) {
	v := strings.TrimSpace(raw)
	v = strings.TrimPrefix(v, "W/")
	v = strings.Trim(v, `"`)
	n, err := strconv.ParseInt(v, 10, 64)
	if err != nil || n < 0 || n == 1<<63-1 {
		return 0, false
	}
	return n, true
}

// put compare-and-swaps the keyset: 200 {"data": <stored keyset>} with the new
// ETag, 409 KEYSET_CONFLICT when If-Match isn't the stored revision, 409
// KEYSET_TRANSITION / ROLLBACK_NOT_CONFIRMED / ROLLBACK_INCOMPLETE outside the
// state machine (Store.Put).
func (h *Handler) put(w http.ResponseWriter, r *http.Request) error {
	raw := r.Header.Get("If-Match")
	if raw == "" {
		return PreconditionRequired()
	}
	ifMatch, ok := parseIfMatch(raw)
	if !ok {
		return shared.Validation("If-Match must be a keyset revision")
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxKeysetBytes))
	if err != nil {
		return shared.Validation("could not read keyset body (64 KiB max)")
	}
	confirm := strings.TrimSpace(r.Header.Get(RollbackHeader)) == "1"
	stored, revision, err := h.store.Put(r.Context(), ifMatch, body, confirm)
	if err != nil {
		return err
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("ETag", etag(revision))
	return shared.WriteData(w, http.StatusOK, stored)
}
