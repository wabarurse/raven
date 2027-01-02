package inknotes

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strconv"
	"strings"

	"github.com/aws/aws-sdk-go-v2/service/s3/types"
	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// Storage is the object store (shared.Storage).
type Storage interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	GetObject(ctx context.Context, key string) (data []byte, contentType string, err error)
}

// Handler wires the ink notebooks' HTTP routes under /api/inknotes. Every route is under /api, so
// only the private door (the tailnet) serves them, the blob reads too (none is a public path).
type Handler struct {
	svc      Service
	storage  Storage
	previews *PreviewStore // nil: page pictures are off (the routes answer 404)
}

func NewHandler(svc Service, storage Storage) *Handler { return &Handler{svc: svc, storage: storage} }

// WithPreviews turns on the page pictures (previews.go): their upload, their list and the pruning after a push.
func (h *Handler) WithPreviews(p *PreviewStore) *Handler {
	h.previews = p
	return h
}

func (h *Handler) RegisterRoutes(r chi.Router) {
	r.Post("/inknotes/sync/push", shared.Handler(h.push))
	r.Get("/inknotes/sync/pull", shared.Handler(h.pull))
	r.Get("/inknotes/sync/snapshot", shared.Handler(h.snapshot))
	// A page's picture (PNG), named by the page's UUID and the SHA-256 of the page file it was drawn from. Registered before the generic blob
	// routes, whose {kind} would also match "preview" but skip the PNG checks.
	r.Put("/inknotes/{id}/blobs/preview/{name}/{hash}", shared.Handler(h.putPreview))
	r.Get("/inknotes/{id}/blobs/preview/{name}/{hash}", shared.Handler(h.getPreview))
	r.Get("/inknotes/{id}/previews", shared.Handler(h.listPreviews))
	// The cover has no name; the manifest and an asset are named by their SHA-256, a page by its UUID and SHA-256 (BlobKey).
	for _, path := range []string{"/inknotes/{id}/blobs/{kind}", "/inknotes/{id}/blobs/{kind}/{name}", "/inknotes/{id}/blobs/{kind}/{name}/{hash}"} {
		r.Put(path, shared.Handler(h.putBlob))
		r.Get(path, shared.Handler(h.getBlob))
	}
}

func (h *Handler) push(w http.ResponseWriter, r *http.Request) error {
	var req PushRequest
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<20)).Decode(&req); err != nil {
		return shared.Validation("invalid JSON body")
	}
	resp, err := h.svc.Push(r.Context(), req)
	if err != nil {
		return err
	}
	h.prunePreviews(r.Context(), req, resp)
	return shared.WriteData(w, http.StatusOK, resp)
}

// prunePreviews drops the pictures the applied notebooks made useless (a deleted notebook loses all of them). The push has committed by now,
// so a failure here is logged and the next push tries again; it is never the client's error.
func (h *Handler) prunePreviews(ctx context.Context, req PushRequest, resp PushResponse) {
	if h.previews == nil {
		return
	}
	for i, res := range resp.Results {
		if res.Status != StatusApplied || i >= len(req.Notebooks) {
			continue
		}
		pages := req.Notebooks[i].Pages
		if req.Notebooks[i].Deleted {
			pages = nil
		}
		if err := h.previews.Prune(ctx, res.ID, pages); err != nil {
			slog.Warn("could not prune page pictures", "notebook", res.ID, "err", err)
		}
	}
}

func (h *Handler) putPreview(w http.ResponseWriter, r *http.Request) error {
	if h.previews == nil {
		return shared.NotFound("page pictures are not enabled")
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, PreviewMaxBytes+1))
	if err != nil {
		return shared.Validation("a page picture is 3 MB at most")
	}
	key, err := h.previews.Put(r.Context(), chi.URLParam(r, "id"), chi.URLParam(r, "name"), chi.URLParam(r, "hash"), data)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"key": key})
}

func (h *Handler) getPreview(w http.ResponseWriter, r *http.Request) error {
	if h.previews == nil {
		return shared.NotFound("page pictures are not enabled")
	}
	data, err := h.previews.Get(r.Context(), chi.URLParam(r, "id"), chi.URLParam(r, "name"), chi.URLParam(r, "hash"))
	if err != nil {
		var missing *types.NoSuchKey
		if errors.As(err, &missing) {
			return shared.NotFound("picture not found")
		}
		return err
	}
	return writeBlob(w, data, "image/png")
}

// listPreviews says which pictures the server holds for a notebook, so a device can send the ones that are missing (pictures of a notebook it
// had deleted and restored, or a backfill after an update).
func (h *Handler) listPreviews(w http.ResponseWriter, r *http.Request) error {
	if h.previews == nil {
		return shared.NotFound("page pictures are not enabled")
	}
	list, err := h.previews.List(r.Context(), strings.ToLower(chi.URLParam(r, "id")))
	if err != nil {
		return err
	}
	return shared.WriteList(w, list)
}

func (h *Handler) pull(w http.ResponseWriter, r *http.Request) error {
	var since int64
	if raw := r.URL.Query().Get("since"); raw != "" {
		n, err := strconv.ParseInt(raw, 10, 64)
		if err != nil || n < 0 {
			return shared.Validation("since must be a revision number")
		}
		since = n
	}
	resp, err := h.svc.Pull(r.Context(), since)
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

func (h *Handler) snapshot(w http.ResponseWriter, r *http.Request) error {
	resp, err := h.svc.Snapshot(r.Context())
	if err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, resp)
}

// maxBlob matches ravenh's blob limit: the largest blobs are PDFs.
const maxBlob = 64 << 20

func blobKey(r *http.Request) (key, contentType, want string, err error) {
	return BlobKey(chi.URLParam(r, "id"), chi.URLParam(r, "kind"), chi.URLParam(r, "name"), chi.URLParam(r, "hash"))
}

func (h *Handler) putBlob(w http.ResponseWriter, r *http.Request) error {
	key, contentType, want, err := blobKey(r)
	if err != nil {
		return err
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxBlob))
	if err != nil {
		return shared.Validation("could not read blob body (64 MB max)")
	}
	if len(data) == 0 {
		return shared.Validation("blob body is empty")
	}
	if sum := sha256.Sum256(data); want != "" && hex.EncodeToString(sum[:]) != want {
		return shared.Validation("blob bytes do not match the SHA-256 in its name")
	}
	// Deliberately no database access: the row may not exist yet (blobs first, then the metadata push).
	if err := h.storage.PutObject(r.Context(), key, data, contentType); err != nil {
		return err
	}
	return shared.WriteData(w, http.StatusOK, map[string]string{"key": key})
}

func (h *Handler) getBlob(w http.ResponseWriter, r *http.Request) error {
	key, _, _, err := blobKey(r)
	if err != nil {
		return err
	}
	data, contentType, err := h.storage.GetObject(r.Context(), key)
	if err != nil {
		var missing *types.NoSuchKey
		if errors.As(err, &missing) {
			return shared.NotFound("blob not found")
		}
		return err
	}
	return writeBlob(w, data, contentType)
}

func writeBlob(w http.ResponseWriter, data []byte, contentType string) error {
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Content-Length", strconv.Itoa(len(data)))
	w.Header().Set("Cache-Control", "private, no-cache")
	_, err := w.Write(data)
	return err
}
