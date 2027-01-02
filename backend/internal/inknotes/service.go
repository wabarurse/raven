// Package inknotes is the server side of ravenink's notebooks (mobile/ink): a notebook is a row of
// metadata plus a handful of blobs (its manifest, one file per page, its image / PDF assets and its
// cover) kept in object storage under inknotes/<id>/…. Nothing here touches the hnotes tables:
// ravenh reads those, and a notebook of the ink engine's format there would break it.
//
// The protocol is local-first and mirrors ravenh's: the device uploads the blobs that changed
// (PUT, no database writes), then pushes one metadata record per changed notebook; it pulls what
// changed after the last revision it saw. Conflicts are last-writer-wins per notebook.
package inknotes

import (
	"context"
	"regexp"
	"strings"
	"time"

	"github.com/wabarurse/raven/internal/shared"
)

// PageRef names one page file of a notebook and the SHA-256 (hex) of its bytes, so a device downloads
// only the pages whose hash differs from its own file.
type PageRef struct {
	ID   string `json:"id"`
	Hash string `json:"hash"`
}

// Notebook is the metadata of one notebook, as pushed by a device and as pulled.
type Notebook struct {
	ID         string `json:"id"`
	Title      string `json:"title"`
	Bookmarked bool   `json:"bookmarked"`
	PageCount  int    `json:"pageCount"`
	// CoverTone is the paper of the first page ("dark" or "light"), so a library can draw a placeholder
	// of the right colour before the cover has downloaded.
	CoverTone string `json:"coverTone"`
	HasCover  bool   `json:"hasCover"`
	// ManifestHash, Pages and Assets list the blobs that make up the notebook (assets by SHA-256 name).
	ManifestHash string    `json:"manifestHash"`
	Pages        []PageRef `json:"pages"`
	Assets       []string  `json:"assets"`
	CreatedAt    time.Time `json:"createdAt"`
	// EditedAt is the device's clock at the edit: what last-writer-wins compares.
	EditedAt time.Time `json:"editedAt"`
	// Revision is the server's delivery order (stamped by the database on every change); ignored in a push.
	Revision int64 `json:"revision"`
	// BaseRevision (push only) is the revision the device last saw of this notebook; 0 for a notebook the
	// server has never given it.
	BaseRevision int64 `json:"baseRevision,omitempty"`
	// Deleted (push: the device deleted it; pull: only in a rejected push's copy of the server's row).
	Deleted bool `json:"deleted"`
	// FolderID is the folder the notebook is in (null: the top of the library). In a push, a key that is absent leaves the stored folder
	// alone (a build from before folders never sends it), null moves the notebook to the top, an id moves it into that folder.
	FolderID FolderRef `json:"folderId"`
}

// Tombstone says a notebook was deleted, at which revision, and when by the deleting device's clock (what a device that edited the
// notebook meanwhile compares its own edit with).
type Tombstone struct {
	ID       string    `json:"id"`
	Revision int64     `json:"revision"`
	EditedAt time.Time `json:"editedAt"`
}

type PushRequest struct {
	ClientTime time.Time `json:"clientTime"`
	// Folders are applied before Notebooks, in the order given (a parent before its children), so a notebook can be pushed into a folder
	// created in the same request.
	Folders   []Folder   `json:"folders"`
	Notebooks []Notebook `json:"notebooks"`
}

// Result statuses of one pushed notebook.
const (
	// StatusApplied: the server now holds the device's version (Revision is its new revision).
	StatusApplied = "applied"
	// StatusRejected: the server holds a newer edit from another device; Server is its row and the device
	// takes it (keeping its own version as a conflict copy).
	StatusRejected = "rejected"
)

type PushResult struct {
	ID       string `json:"id"`
	Status   string `json:"status"`
	Revision int64  `json:"revision"`
	// Conflict: another device changed the notebook since the device's base, and the device's edit was the
	// later one, so it won (applied) or lost (rejected).
	Conflict bool `json:"conflict"`
	// FolderID is the folder the server stored the notebook in. It differs from the pushed one when that folder was deleted meanwhile (the
	// notebook goes to the nearest folder above it that is still there); a device takes it.
	FolderID *string `json:"folderId"`
	// Server: for a rejected push, the server's row (the device takes it); for a push applied over a conflict, the row it replaced (the
	// device keeps it as a copy).
	Server *Notebook `json:"server,omitempty"`
}

type PushResponse struct {
	Results       []PushResult   `json:"results"`
	FolderResults []FolderResult `json:"folderResults"`
	ServerTime    time.Time      `json:"serverTime"`
}

// PullResponse: the live notebooks changed after the cursor, the notebooks deleted after it, and the new cursor.
//
// The folders travel in the same response and under the same cursor (one sequence stamps both), as the flat list of what changed: a device
// builds the tree from it.
type PullResponse struct {
	Notebooks      []Notebook  `json:"notebooks"`
	Deleted        []Tombstone `json:"deleted"`
	Folders        []Folder    `json:"folders"`
	DeletedFolders []Tombstone `json:"deletedFolders"`
	Revision       int64       `json:"revision"`
	ServerTime     time.Time   `json:"serverTime"`
}

// Action is what a push does to the stored row.
type Action int

const (
	ActionNone   Action = iota // nothing changes (a delete of a notebook already gone)
	ActionWrite                // the stored row becomes the pushed one
	ActionReject               // the stored row stays, and goes back to the device
)

// Stored is a row as the repository holds it.
type Stored struct {
	Notebook
	Deleted bool
}

// Decision is the pure outcome of one push against the stored row.
type Decision struct {
	Action   Action
	Conflict bool
}

// Decide is last-writer-wins per notebook. `existing` is nil when the server never saw the id.
//
//   - no row: a push of a live notebook creates it; a delete of an unknown id is nothing to do;
//   - the device saw the stored revision (BaseRevision == Revision): nobody else changed it, the push wins;
//   - otherwise another device changed it since the device's base: the later EditedAt wins (a tie goes to
//     the server's row, so two pushes never both think they won), and either way it is a conflict;
//   - a delete pushed over a row already deleted is nothing to do.
func Decide(existing *Stored, in Notebook) Decision {
	if existing == nil {
		return decide(nil, in.Deleted, in.BaseRevision, in.EditedAt)
	}
	return decide(&rowState{Revision: existing.Revision, EditedAt: existing.EditedAt, Deleted: existing.Deleted}, in.Deleted, in.BaseRevision, in.EditedAt)
}

// rowState is what the decision needs of a stored row, notebook or folder.
type rowState struct {
	Revision int64
	EditedAt time.Time
	Deleted  bool
}

func decide(existing *rowState, inDeleted bool, inBase int64, inEdited time.Time) Decision {
	if existing == nil {
		if inDeleted {
			return Decision{Action: ActionNone}
		}
		return Decision{Action: ActionWrite}
	}
	if existing.Deleted && inDeleted {
		return Decision{Action: ActionNone}
	}
	if inBase == existing.Revision {
		return Decision{Action: ActionWrite}
	}
	if inEdited.After(existing.EditedAt) {
		return Decision{Action: ActionWrite, Conflict: true}
	}
	return Decision{Action: ActionReject, Conflict: true}
}

// Repository is the data access contract.
type Repository interface {
	// Apply runs `decide` against the stored row (nil when none) under a lock on the id and, when it says
	// write, stores `in` (insert, or update with deleted_at set when in.Deleted, cleared otherwise).
	Apply(ctx context.Context, in Notebook, decide func(existing *Stored) Decision) (PushResult, error)
	// ApplyFolder is Apply for a folder, and also enforces the tree's rules (see folders_repository.go): the parent exists, no cycle, the depth cap,
	// sibling names unique; a delete moves the folder's notebooks and subfolders up one level in the same transaction (or deletes them too).
	ApplyFolder(ctx context.Context, in Folder, decide func(existing *StoredFolder) Decision) (FolderResult, error)
	// Changes returns what changed after `since`: the live rows, the tombstones, and the highest revision stored, notebooks and folders in one
	// consistent read.
	Changes(ctx context.Context, since int64) (ChangeSet, error)
}

// ChangeSet is the result of one pull's read.
type ChangeSet struct {
	Notebooks      []Notebook
	Deleted        []Tombstone
	Folders        []Folder
	DeletedFolders []Tombstone
	Highest        int64
}

// Service validates and applies pushes and serves pulls.
type Service interface {
	Push(ctx context.Context, req PushRequest) (PushResponse, error)
	Pull(ctx context.Context, since int64) (PullResponse, error)
	Snapshot(ctx context.Context) (PullResponse, error)
}

type service struct {
	repo Repository
	now  func() time.Time
}

func NewService(repo Repository) Service {
	return &service{repo: repo, now: func() time.Time { return time.Now().UTC() }}
}

var (
	uuidRE = regexp.MustCompile(`^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`)
	hashRE = regexp.MustCompile(`^[0-9a-f]{64}$`)
)

const (
	maxTitle       = 500
	maxPages       = 20000
	maxAssets      = 20000
	maxPushSize    = 200
	maxPushFolders = 500
)

// Validate checks a pushed notebook; the message is safe to show a client.
func Validate(n *Notebook) error {
	if !uuidRE.MatchString(n.ID) {
		return shared.Validation("notebook id must be a UUID")
	}
	n.ID = strings.ToLower(n.ID)
	n.Title = strings.TrimSpace(n.Title)
	if len(n.Title) > maxTitle {
		return shared.Validation("title is too long")
	}
	if n.FolderID.ID != nil {
		if !uuidRE.MatchString(*n.FolderID.ID) {
			return shared.Validation("folderId must be a UUID or null")
		}
		lower := strings.ToLower(*n.FolderID.ID)
		n.FolderID.ID = &lower
	}
	if n.CoverTone == "" {
		n.CoverTone = "dark"
	}
	if n.CoverTone != "dark" && n.CoverTone != "light" {
		return shared.Validation("coverTone must be dark or light")
	}
	if n.PageCount < 0 || n.PageCount > maxPages {
		return shared.Validation("pageCount out of range")
	}
	if n.Deleted {
		// A delete carries no content: keep what the row has.
		return nil
	}
	if n.ManifestHash != "" && !hashRE.MatchString(n.ManifestHash) {
		return shared.Validation("manifestHash must be a SHA-256 in hex")
	}
	if len(n.Pages) > maxPages || len(n.Assets) > maxAssets {
		return shared.Validation("too many pages or assets")
	}
	for i := range n.Pages {
		if !uuidRE.MatchString(n.Pages[i].ID) || !hashRE.MatchString(n.Pages[i].Hash) {
			return shared.Validation("a page needs a UUID id and a SHA-256 hash")
		}
		n.Pages[i].ID = strings.ToLower(n.Pages[i].ID)
	}
	for _, a := range n.Assets {
		if !hashRE.MatchString(a) {
			return shared.Validation("an asset is named by its SHA-256 in hex")
		}
	}
	if n.Pages == nil {
		n.Pages = []PageRef{}
	}
	if n.Assets == nil {
		n.Assets = []string{}
	}
	if n.CreatedAt.IsZero() {
		n.CreatedAt = n.EditedAt
	}
	return nil
}

func (s *service) Push(ctx context.Context, req PushRequest) (PushResponse, error) {
	if len(req.Notebooks) > maxPushSize {
		return PushResponse{}, shared.Validation("too many notebooks in one push")
	}
	if len(req.Folders) > maxPushFolders {
		return PushResponse{}, shared.Validation("too many folders in one push")
	}
	for i := range req.Folders {
		if err := ValidateFolder(&req.Folders[i]); err != nil {
			return PushResponse{}, err
		}
	}
	for i := range req.Notebooks {
		if err := Validate(&req.Notebooks[i]); err != nil {
			return PushResponse{}, err
		}
		if req.Notebooks[i].EditedAt.IsZero() {
			return PushResponse{}, shared.Validation("editedAt is required")
		}
	}
	out := PushResponse{Results: make([]PushResult, 0, len(req.Notebooks)), FolderResults: make([]FolderResult, 0, len(req.Folders))}
	for _, f := range req.Folders {
		res, err := s.repo.ApplyFolder(ctx, f, func(existing *StoredFolder) Decision { return DecideFolder(existing, f) })
		if err != nil {
			return PushResponse{}, err
		}
		out.FolderResults = append(out.FolderResults, res)
	}
	for _, n := range req.Notebooks {
		res, err := s.repo.Apply(ctx, n, func(existing *Stored) Decision { return Decide(existing, n) })
		if err != nil {
			return PushResponse{}, err
		}
		out.Results = append(out.Results, res)
	}
	out.ServerTime = s.now()
	return out, nil
}

func (s *service) Pull(ctx context.Context, since int64) (PullResponse, error) {
	c, err := s.repo.Changes(ctx, since)
	if err != nil {
		return PullResponse{}, err
	}
	out := PullResponse{Notebooks: c.Notebooks, Deleted: c.Deleted, Folders: c.Folders, DeletedFolders: c.DeletedFolders, Revision: c.Highest, ServerTime: s.now()}
	if out.Notebooks == nil {
		out.Notebooks = []Notebook{}
	}
	if out.Deleted == nil {
		out.Deleted = []Tombstone{}
	}
	if out.Folders == nil {
		out.Folders = []Folder{}
	}
	if out.DeletedFolders == nil {
		out.DeletedFolders = []Tombstone{}
	}
	if out.Revision < since {
		out.Revision = since
	}
	return out, nil
}

// Snapshot is the hydration read: every live notebook and folder, no tombstones (a fresh device has nothing to delete).
func (s *service) Snapshot(ctx context.Context) (PullResponse, error) {
	resp, err := s.Pull(ctx, 0)
	if err != nil {
		return PullResponse{}, err
	}
	resp.Deleted = []Tombstone{}
	resp.DeletedFolders = []Tombstone{}
	return resp, nil
}

// Blob keys: canonical object-storage keys. `kind` is one of manifest, page, asset, cover, preview. Every blob but the cover is named by its
// content: the manifest by its SHA-256 (`name`), a page by its UUID (`name`) and SHA-256 (`hash`), an asset by its SHA-256 (`name`). So an
// upload never takes the place of another version's bytes: a device whose push is then rejected (another device's later edit won), or
// never comes (it lost the connection), leaves only an extra object, and the files the row lists stay what their hashes say.
// `want` is the SHA-256 the uploaded bytes must have ("" for the cover).
func BlobKey(notebookID, kind, name, hash string) (key, contentType, want string, err error) {
	id := strings.ToLower(notebookID)
	if !uuidRE.MatchString(id) {
		return "", "", "", shared.Validation("notebook id must be a UUID")
	}
	name, hash = strings.ToLower(name), strings.ToLower(hash)
	switch kind {
	case "manifest":
		if !hashRE.MatchString(name) || hash != "" {
			return "", "", "", shared.Validation("a manifest is named by its SHA-256 in hex")
		}
		return "inknotes/" + id + "/manifests/" + name + ".rinkm", "application/octet-stream", name, nil
	case "cover":
		if name != "" || hash != "" {
			return "", "", "", shared.Validation("the cover has no name")
		}
		return "inknotes/" + id + "/cover.png", "image/png", "", nil
	case "page":
		if !uuidRE.MatchString(name) || !hashRE.MatchString(hash) {
			return "", "", "", shared.Validation("a page is named by its UUID and the SHA-256 of its bytes")
		}
		return "inknotes/" + id + "/pages/" + name + "/" + hash + ".rinkp", "application/octet-stream", hash, nil
	case "asset":
		if !hashRE.MatchString(name) || hash != "" {
			return "", "", "", shared.Validation("an asset is named by its SHA-256 in hex")
		}
		return "inknotes/" + id + "/assets/" + name + ".img", "application/octet-stream", name, nil
	case "preview":
		// A page's picture, named by the page's UUID and the hash of the page file it shows (previews.go). The picture's own bytes have no
		// known hash (it is a render), so `want` is empty; CheckPreview vets them instead.
		if !uuidRE.MatchString(name) || !hashRE.MatchString(hash) {
			return "", "", "", shared.Validation("a page picture is named by the page's UUID and the SHA-256 of the page file")
		}
		return "inknotes/" + id + "/previews/" + name + "/" + hash + ".png", "image/png", "", nil
	}
	return "", "", "", shared.Validation("kind must be manifest, page, asset, cover or preview")
}
