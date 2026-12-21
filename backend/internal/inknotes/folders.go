package inknotes

import (
	"encoding/json"
	"strconv"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/wabarurse/raven/internal/shared"
)

// Folders of ravenink's library. A folder is synced like a notebook (client-generated id, the device's edit clock for last-writer-wins, a
// tombstone, the shared revision), carries a name and its parent, and holds nothing else: the notebooks point at it (Notebook.FolderID).
//
// The server stores the tree flat and never walks it on a read: a pull returns the folders that changed and the device builds the tree. The
// rules below are enforced on write only.
const (
	maxFolderName  = 200
	maxFolderDepth = 32
)

// The two tree rules a move can break because of what ANOTHER device did meanwhile (see writeFolder): for a folder the server already has,
// they are not an error but a lost move.
var (
	errFolderCycle   = shared.Validation("a folder cannot be moved into itself or one of its subfolders")
	errFolderTooDeep = shared.Validation("folders are nested too deep (32 levels at most)")
)

// FolderRef is a notebook's folder in JSON: a key that is absent (Set false), null (Set, ID nil: the top of the library) or an id.
type FolderRef struct {
	Set bool
	ID  *string
}

func (f *FolderRef) UnmarshalJSON(data []byte) error {
	f.Set = true
	if string(data) == "null" {
		f.ID = nil
		return nil
	}
	var id string
	if err := json.Unmarshal(data, &id); err != nil {
		return shared.Validation("folderId must be a UUID or null")
	}
	f.ID = &id
	return nil
}

func (f FolderRef) MarshalJSON() ([]byte, error) {
	if f.ID == nil {
		return []byte("null"), nil
	}
	return json.Marshal(*f.ID)
}

// Folder is one folder as pushed and as pulled.
type Folder struct {
	ID string `json:"id"`
	// ParentID is the folder it is in (null: the top of the library).
	ParentID  *string   `json:"parentId"`
	Name      string    `json:"name"`
	CreatedAt time.Time `json:"createdAt"`
	// EditedAt is the device's clock at the edit: what last-writer-wins compares.
	EditedAt time.Time `json:"editedAt"`
	// Revision is the server's delivery order (shared with the notebooks); ignored in a push.
	Revision int64 `json:"revision"`
	// BaseRevision (push only) is the revision the device last saw of this folder; 0 for a folder the server has never given it.
	BaseRevision int64 `json:"baseRevision,omitempty"`
	// Deleted (push only): the device deleted the folder. Its notebooks and subfolders move up to its parent, unless DeleteContents.
	Deleted bool `json:"deleted"`
	// DeleteContents (push, with Deleted): delete everything inside too, at any depth, in the same transaction.
	DeleteContents bool `json:"deleteContents,omitempty"`
}

// StoredFolder is a folder row as the repository holds it.
type StoredFolder struct {
	Folder
	Deleted bool
}

// FolderResult is the outcome of one pushed folder. Server is the row as the server stored it when that differs from what was pushed (the
// name got a suffix because a sibling already had it, or the parent was deleted meanwhile and the folder went to the nearest one above it that
// is still there), and the winning row of a rejected push; a device takes it.
type FolderResult struct {
	ID       string  `json:"id"`
	Status   string  `json:"status"`
	Revision int64   `json:"revision"`
	Conflict bool    `json:"conflict"`
	Server   *Folder `json:"server,omitempty"`
}

// DecideFolder is Decide for folders: the same last-writer-wins.
func DecideFolder(existing *StoredFolder, in Folder) Decision {
	if existing == nil {
		return decide(nil, in.Deleted, in.BaseRevision, in.EditedAt)
	}
	return decide(&rowState{Revision: existing.Revision, EditedAt: existing.EditedAt, Deleted: existing.Deleted}, in.Deleted, in.BaseRevision, in.EditedAt)
}

// ValidateFolder checks a pushed folder; the message is safe to show a client.
func ValidateFolder(f *Folder) error {
	if !uuidRE.MatchString(f.ID) {
		return shared.Validation("folder id must be a UUID")
	}
	f.ID = strings.ToLower(f.ID)
	if f.ParentID != nil {
		if !uuidRE.MatchString(*f.ParentID) {
			return shared.Validation("parentId must be a UUID or null")
		}
		lower := strings.ToLower(*f.ParentID)
		if lower == f.ID {
			return shared.Validation("a folder cannot be its own parent")
		}
		f.ParentID = &lower
	}
	if f.EditedAt.IsZero() {
		return shared.Validation("editedAt is required")
	}
	if f.CreatedAt.IsZero() {
		f.CreatedAt = f.EditedAt
	}
	if f.Deleted {
		// A delete carries no content: the row keeps its name and parent.
		if f.Name == "" {
			f.Name = "-"
		}
		return nil
	}
	name, err := CleanFolderName(f.Name)
	if err != nil {
		return err
	}
	f.Name = name
	return nil
}

// CleanFolderName trims a folder's name and refuses an empty one, a long one or one with control characters.
func CleanFolderName(raw string) (string, error) {
	name := strings.TrimSpace(raw)
	if name == "" {
		return "", shared.Validation("a folder needs a name")
	}
	if utf8.RuneCountInString(name) > maxFolderName {
		return "", shared.Validation("folder name is too long (200 characters at most)")
	}
	for _, r := range name {
		if unicode.IsControl(r) {
			return "", shared.Validation("folder name has a control character")
		}
	}
	return name, nil
}

// suffixedName is `name` with " 2", " 3", … appended (the base is cut so the whole stays within the limit): what a folder is called when a
// sibling already has its name.
func suffixedName(name string, n int) string {
	suffix := " " + strconv.Itoa(n)
	runes := []rune(name)
	if len(runes)+len(suffix) > maxFolderName {
		runes = runes[:maxFolderName-len(suffix)]
	}
	return strings.TrimRightFunc(string(runes), unicode.IsSpace) + suffix
}

// Link is one folder on the way up from a folder to the top of the library.
type Link struct {
	ID    string
	Live  bool
	Above *string
}

// Placement is where a folder (or a notebook) ends up in the tree.
type Placement struct {
	// Parent is the nearest folder, at or above the requested one, that is not deleted (nil: the top of the library).
	Parent *string
	// Depth is the number of folders from the top down to Parent, Parent included (0 at the top).
	Depth int
}

// Place resolves the requested parent against the chain of folders above it (`chain` starts at the requested parent and goes up, ending at a folder with no
// parent or where the walk stopped at the depth cap). `self` is the folder being placed ("" for a notebook). It refuses a cycle (self is in the chain) and a
// chain that reaches the cap, and skips deleted folders (a folder moved into a parent another device deleted goes to the parent's own parent).
func Place(chain []Link, self string) (Placement, error) {
	if len(chain) == 0 {
		return Placement{}, nil
	}
	for _, link := range chain {
		if self != "" && link.ID == self {
			return Placement{}, errFolderCycle
		}
	}
	last := chain[len(chain)-1]
	if len(chain) >= maxFolderDepth && last.Above != nil {
		return Placement{}, errFolderTooDeep
	}
	for i, link := range chain {
		if link.Live {
			id := link.ID
			return Placement{Parent: &id, Depth: len(chain) - i}, nil
		}
	}
	return Placement{}, nil
}
