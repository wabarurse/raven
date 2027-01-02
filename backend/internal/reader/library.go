// Package reader is what the read-only MCP server (internal/mcp) shows of the owner's data: notes (Markdown) and ravenink's handwritten
// notebooks (a picture per page). It has no write path: the Library interface has no write method, the Postgres implementation runs
// every query in a READ ONLY transaction (the database refuses a write, whatever a future query says), and the pictures interface only lists
// and gets. Deleted notes and notebooks (deleted_at set) are never returned.
package reader

import (
	"context"
	"errors"
	"time"

	"github.com/wabarurse/raven/internal/inknotes"
)

type Kind string

const (
	KindNote     Kind = "note"
	KindNotebook Kind = "notebook"
)

// Entry is one line of a search or of the recent list.
type Entry struct {
	Kind   Kind
	ID     string
	Title  string
	Edited time.Time
	Pages  int // notebooks only
}

type Note struct {
	ID, Title, Content string
	Edited             time.Time
}

type Notebook struct {
	ID, Title string
	Edited    time.Time
	Pages     []inknotes.PageRef
}

// ErrNotFound: no such live item (a deleted one is the same as one that never was).
var ErrNotFound = errors.New("not found")

// Library reads the notes and notebooks.
type Library interface {
	// Search matches titles only: case-insensitive, the query taken literally (no wildcards). Best match first (the whole title, then
	// a title starting with it, then containing it), then the most recently edited.
	Search(ctx context.Context, query string, kinds []Kind, limit int) ([]Entry, error)
	Recent(ctx context.Context, kinds []Kind, limit int) ([]Entry, error)
	Note(ctx context.Context, id string) (Note, error)
	Notebook(ctx context.Context, id string) (Notebook, error)
}

// Pictures reads the pictures of notebook pages (inknotes.PreviewStore).
type Pictures interface {
	List(ctx context.Context, notebookID string) ([]inknotes.Preview, error)
	Get(ctx context.Context, notebookID, pageID, hash string) ([]byte, error)
}
