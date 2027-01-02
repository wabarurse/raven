package inknotes

import (
	"bytes"
	"context"
	"image"
	"image/png"
	"sort"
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
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
	GetObject(ctx context.Context, key string) (data []byte, contentType string, err error)
	ListObjects(ctx context.Context, prefix string) ([]shared.Object, error)
	DeleteObject(ctx context.Context, key string) error
}

// PreviewStore keeps the pictures of the notebooks' pages.
type PreviewStore struct{ store ObjectStore }

func NewPreviewStore(store ObjectStore) *PreviewStore { return &PreviewStore{store: store} }

// CheckPreview refuses anything that is not a PNG of at most PreviewMaxBytes and PreviewMaxSide pixels a side, so what the reader hands an
// agent is always a real picture of a size it may send.
func CheckPreview(data []byte) error {
	if len(data) == 0 {
		return shared.Validation("picture body is empty")
	}
	if len(data) > PreviewMaxBytes {
		return shared.Validation("a page picture is 3 MB at most")
	}
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || format != "png" {
		return shared.Validation("a page picture must be a PNG")
	}
	if cfg.Width < 1 || cfg.Height < 1 || cfg.Width > PreviewMaxSide || cfg.Height > PreviewMaxSide {
		return shared.Validation("a page picture is 2000 pixels a side at most")
	}
	if _, err := png.Decode(bytes.NewReader(data)); err != nil {
		return shared.Validation("a page picture must be a whole PNG")
	}
	return nil
}

// Put stores a picture after CheckPreview and returns its key.
func (p *PreviewStore) Put(ctx context.Context, notebookID, pageID, hash string, data []byte) (string, error) {
	key, contentType, _, err := BlobKey(notebookID, "preview", pageID, hash)
	if err != nil {
		return "", err
	}
	if err := CheckPreview(data); err != nil {
		return "", err
	}
	return key, p.store.PutObject(ctx, key, data, contentType)
}

// Get returns a picture's bytes; the error of the object store when it is not there.
func (p *PreviewStore) Get(ctx context.Context, notebookID, pageID, hash string) ([]byte, error) {
	key, _, _, err := BlobKey(notebookID, "preview", pageID, hash)
	if err != nil {
		return nil, err
	}
	data, _, err := p.store.GetObject(ctx, key)
	return data, err
}

func previewPrefix(notebookID string) string {
	return "inknotes/" + strings.ToLower(notebookID) + "/previews/"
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
		rest := strings.TrimSuffix(strings.TrimPrefix(o.Key, previewPrefix(notebookID)), ".png")
		page, hash, ok := strings.Cut(rest, "/")
		if !ok || !uuidRE.MatchString(page) || !hashRE.MatchString(hash) {
			continue
		}
		out = append(out, Preview{PageID: page, Hash: hash, Size: o.Size, Modified: o.Modified})
	}
	return out, nil
}

// Prune drops the pictures a notebook's current pages made useless; `pages` is the list the server now holds (nil for a deleted notebook:
// every picture goes). A page keeps only the picture of its current hash when it has one; when it has not (the device has not sent it yet,
// or never will) the newest picture stays, so the reader can still show the page and say it is older than the ink. Pages no longer in
// the notebook lose all their pictures.
func (p *PreviewStore) Prune(ctx context.Context, notebookID string, pages []PageRef) error {
	all, err := p.List(ctx, notebookID)
	if err != nil {
		return err
	}
	current := make(map[string]string, len(pages))
	for _, pg := range pages {
		current[pg.ID] = pg.Hash
	}
	byPage := map[string][]Preview{}
	for _, pv := range all {
		byPage[pv.PageID] = append(byPage[pv.PageID], pv)
	}
	for page, versions := range byPage {
		keep := ""
		if hash, ok := current[page]; ok {
			keep = hash
			found := false
			for _, v := range versions {
				found = found || v.Hash == hash
			}
			if !found {
				sort.Slice(versions, func(i, j int) bool { return versions[i].Modified.After(versions[j].Modified) })
				keep = versions[0].Hash
			}
		}
		for _, v := range versions {
			if v.Hash == keep {
				continue
			}
			key, _, _, err := BlobKey(notebookID, "preview", v.PageID, v.Hash)
			if err != nil {
				return err
			}
			if err := p.store.DeleteObject(ctx, key); err != nil {
				return err
			}
		}
	}
	return nil
}
