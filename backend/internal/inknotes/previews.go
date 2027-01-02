package inknotes

import (
	"bytes"
	"context"
	"image"
	_ "image/png" // the one format a picture may have
	"log/slog"
	"strings"
	"time"

	"github.com/wabarurse/raven/internal/shared"
)

// Page pictures: one PNG per page, so the read-only MCP server (internal/reader) can show a handwritten page to an agent.
//
// A picture is named by the page's UUID and the SHA-256 of the page file it was drawn from (the `hash` of the notebook's PageRef), exactly like
// the page blob itself: inknotes/<id>/previews/<page id>/<page hash>.png. So a picture is never mistaken for a newer version of the page: when
// the page's hash moves on and no picture for the new hash has arrived yet, the reader finds a picture whose hash is not the page's and says
// it is older than the ink. Pictures are derived data; the notebook stays complete without them (an app that sends none keeps working).
const (
	// PreviewMaxBytes is the largest picture the server stores: a 2000 px PNG at this size is at most 4 MB as base64, inside the 5 MB the reader allows.
	PreviewMaxBytes = 3 << 20
	// PreviewMaxSide is the longest side of a stored picture, in pixels.
	PreviewMaxSide = 2000
	// pruneTimeout bounds the background clean-up after one push.
	pruneTimeout = 2 * time.Minute
)

// Preview is one stored picture.
type Preview struct {
	PageID   string    `json:"pageId"`
	Hash     string    `json:"hash"`
	Size     int64     `json:"size"`
	Modified time.Time `json:"-"`
}

// ObjectStore is the part of the object store the pictures need (shared.Storage).
type ObjectStore interface {
	Storage
	ListObjects(ctx context.Context, prefix string) ([]shared.Object, error)
	DeleteObject(ctx context.Context, key string) error
}

// PageSource says what the server holds now (the repository): which pictures are needed is decided from it, never from a request.
type PageSource interface {
	// LivePages returns the pages of a notebook; live is false when it is deleted or unknown.
	LivePages(ctx context.Context, notebookID string) (pages []PageRef, live bool, err error)
	// RecentlyDeleted returns the notebooks deleted in the last hour.
	RecentlyDeleted(ctx context.Context) ([]string, error)
}

// PreviewStore keeps the pictures of the notebooks' pages. Every key it writes, reads or deletes comes from previewKey, so it cannot touch ink,
// pages, assets or covers.
type PreviewStore struct {
	store ObjectStore
	rows  PageSource
}

func NewPreviewStore(store ObjectStore, rows PageSource) *PreviewStore {
	return &PreviewStore{store: store, rows: rows}
}

func previewPrefix(notebookID string) string {
	return "inknotes/" + strings.ToLower(notebookID) + "/previews/"
}

func previewKey(notebookID, pageID, hash string) (string, error) {
	if !uuidRE.MatchString(notebookID) || !uuidRE.MatchString(pageID) || !hashRE.MatchString(strings.ToLower(hash)) {
		return "", shared.Validation("a page picture is named by the notebook's UUID, the page's UUID and the SHA-256 of the page file")
	}
	return previewPrefix(notebookID) + strings.ToLower(pageID+"/"+hash) + ".png", nil
}

// CheckPreview refuses anything that is not a PNG of at most PreviewMaxBytes and PreviewMaxSide pixels a side. It reads the header only.
func CheckPreview(data []byte) error {
	if len(data) > PreviewMaxBytes {
		return shared.Validation("a page picture is 3 MB at most")
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || format != "png" {
		return shared.Validation("a page picture must be a PNG")
	}
	if cfg.Width > PreviewMaxSide || cfg.Height > PreviewMaxSide {
		return shared.Validation("a page picture is 2000 pixels a side at most")
	}
	return nil
}

// decoding holds the right to have a decoded picture in memory. One takes up to 32 MB (2000 by 2000, 16 bits a channel) whatever its file size,
// so at most two exist at a time in the process, however many uploads and agents there are.
var decoding = make(chan struct{}, 2)

// WithDecoded checks a picture, decodes it and hands it to use, which must not keep it.
func WithDecoded(ctx context.Context, data []byte, use func(image.Image)) error {
	if err := CheckPreview(data); err != nil {
		return err
	}
	select {
	case decoding <- struct{}{}:
		defer func() { <-decoding }()
	case <-ctx.Done():
		return ctx.Err()
	}
	img, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return shared.Validation("a page picture must be a whole PNG")
	}
	use(img)
	return nil
}

// Put stores a picture of a live notebook and returns its key. Whether the notebook is live is asked after the write: a delete that commits
// before that is seen here, one that commits later lists the picture when it cleans up, so either way none is left behind.
func (p *PreviewStore) Put(ctx context.Context, notebookID, pageID, hash string, data []byte) (string, error) {
	key, err := previewKey(notebookID, pageID, hash)
	if err != nil {
		return "", err
	}
	if err := WithDecoded(ctx, data, func(image.Image) {}); err != nil {
		return "", err
	}
	if err := p.store.PutObject(ctx, key, data, "image/png"); err != nil {
		return "", err
	}
	_, live, err := p.rows.LivePages(ctx, notebookID)
	if err != nil {
		return "", err
	}
	if !live {
		if err := p.store.DeleteObject(ctx, key); err != nil {
			return "", err
		}
		return "", shared.NotFound("the server has no such notebook: push it, then send its pictures")
	}
	return key, nil
}

// Get returns a picture's bytes; the error of the object store when it is not there.
func (p *PreviewStore) Get(ctx context.Context, notebookID, pageID, hash string) ([]byte, error) {
	key, err := previewKey(notebookID, pageID, hash)
	if err != nil {
		return nil, err
	}
	data, _, err := p.store.GetObject(ctx, key)
	return data, err
}

// List returns the pictures stored for a notebook, every page and every page version.
func (p *PreviewStore) List(ctx context.Context, notebookID string) ([]Preview, error) {
	if !uuidRE.MatchString(notebookID) {
		return nil, shared.Validation("notebook id must be a UUID")
	}
	objects, err := p.store.ListObjects(ctx, previewPrefix(notebookID))
	if err != nil {
		return nil, err
	}
	out := make([]Preview, 0, len(objects))
	for _, o := range objects {
		page, hash, _ := strings.Cut(strings.TrimSuffix(strings.TrimPrefix(o.Key, previewPrefix(notebookID)), ".png"), "/")
		if key, err := previewKey(notebookID, page, hash); err != nil || key != o.Key {
			continue
		}
		out = append(out, Preview{PageID: page, Hash: hash, Size: o.Size, Modified: o.Modified})
	}
	return out, nil
}

// Best picks the picture that shows each page: the one of its current hash, else the newest of an earlier one (drawn from older ink). A page
// without any is not in the result. The reader shows exactly these and Prune keeps exactly these.
func Best(pages []PageRef, stored []Preview) map[string]Preview {
	current := make(map[string]string, len(pages))
	for _, pg := range pages {
		current[pg.ID] = pg.Hash
	}
	best := map[string]Preview{}
	for _, pv := range stored {
		hash, inNotebook := current[pv.PageID]
		if !inNotebook {
			continue
		}
		b, found := best[pv.PageID]
		if !found || pv.Hash == hash || (b.Hash != hash && pv.Modified.After(b.Modified)) {
			best[pv.PageID] = pv
		}
	}
	return best
}

// Prune drops the pictures of a notebook that no page needs any more (all of them when it is deleted). The pictures are listed BEFORE the row is
// read: a picture that arrives meanwhile is not on the list, and the row is at least as new as every picture on it, so a push from another
// device in between never costs the picture it is about to need.
func (p *PreviewStore) Prune(ctx context.Context, notebookID string) error {
	stored, err := p.List(ctx, notebookID)
	if err != nil || len(stored) == 0 {
		return err
	}
	pages, _, err := p.rows.LivePages(ctx, notebookID)
	if err != nil {
		return err
	}
	best := Best(pages, stored)
	for _, pv := range stored {
		if best[pv.PageID].Hash == pv.Hash {
			continue
		}
		key, err := previewKey(notebookID, pv.PageID, pv.Hash)
		if err != nil {
			return err
		}
		if err := p.store.DeleteObject(ctx, key); err != nil {
			return err
		}
	}
	return nil
}

// PruneAfter cleans up after a committed push, in the background: the device has its answer already, so a slow or broken object store can
// neither delay nor fail a sync. What is left over after a failure goes at a later push.
func (p *PreviewStore) PruneAfter(req PushRequest, resp PushResponse) {
	var ids []string
	for _, res := range resp.Results {
		if res.Status == StatusApplied {
			ids = append(ids, res.ID)
		}
	}
	if len(ids) == 0 && len(req.Folders) == 0 {
		return
	}
	go func() {
		defer func() {
			if r := recover(); r != nil { // no HTTP recoverer out here: a bug in the clean-up must not take the API down
				slog.Error("pruning page pictures panicked", "panic", r)
			}
		}()
		ctx, cancel := context.WithTimeout(context.Background(), pruneTimeout)
		defer cancel()
		// Also what was deleted lately: a folder deleted with its contents takes notebooks along that the push does not name, and a deleted
		// notebook has no next push to try again at.
		deleted, err := p.rows.RecentlyDeleted(ctx)
		if err != nil {
			slog.Warn("could not list deleted notebooks", "err", err)
		}
		for _, id := range append(ids, deleted...) {
			if err := p.Prune(ctx, id); err != nil {
				slog.Warn("could not prune page pictures", "notebook", id, "err", err)
				return // the store is unwell: the next push tries again
			}
		}
	}()
}
