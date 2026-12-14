package inkbackfill

import (
	"context"
	"fmt"
	"os"
	"sort"

	"github.com/wabarurse/raven/internal/inknotes"
)

// Store is where the blobs go (shared.Storage satisfies it): the same interface the inknotes handler uses.
type Store interface {
	PutObject(ctx context.Context, key string, data []byte, contentType string) error
}

// Action is what a run does with one notebook.
type Action string

const (
	// Insert: the server has no such notebook.
	Insert Action = "insert"
	// Update: it has an older or different version and --update was given.
	Update Action = "update"
	// SkipUnchanged: the server's row lists exactly these files: nothing to do (a re-run).
	SkipUnchanged Action = "skip (already there, identical)"
	// SkipDiffers: the server has a notebook of this id with other content (edited on a device, or converted again with different options): left alone unless --update.
	SkipDiffers Action = "skip (already there, different: --update replaces it)"
	// SkipDeleted: a device deleted it after an earlier run: it is not brought back.
	SkipDeleted Action = "skip (deleted on the server)"
	// SkipEditedOnDevice: --update was given, but the server's version was edited after the Goodnotes file (on a device): replacing it would lose those
	// edits, so it is left unless --overwrite-device-edits says to lose them.
	SkipEditedOnDevice Action = "skip (edited on a device after the Goodnotes file: --update would lose those edits; --overwrite-device-edits replaces them)"
)

// Plan is what one notebook would do.
type Plan struct {
	Package  Package
	Action   Action
	Existing *inknotes.Notebook
	// Blobs are the objects an Insert or Update uploads, by key.
	Blobs []Blob
}

type Blob struct {
	Key         string
	ContentType string
	Path        string
	Size        int64
	Hash        string
}

func (p Plan) Writes() bool { return p.Action == Insert || p.Action == Update }

// Notebook is the row a push of this package makes: what a device's sync would push for the same package.
func (p *Package) Notebook() inknotes.Notebook {
	pages := make([]inknotes.PageRef, 0, len(p.PageFiles))
	for _, f := range p.PageFiles {
		pages = append(pages, inknotes.PageRef{ID: f.ID, Hash: f.Hash})
	}
	assets := make([]string, 0, len(p.Assets))
	for _, f := range p.Assets {
		assets = append(assets, f.Hash)
	}
	return inknotes.Notebook{
		ID: p.Meta.NotebookID, Title: p.Meta.Title, PageCount: p.Meta.PageCount, CoverTone: p.Meta.CoverTone, HasCover: false,
		ManifestHash: p.Manifest.Hash, Pages: pages, Assets: assets, CreatedAt: p.CreatedAt, EditedAt: p.EditedAt,
	}
}

// Same reports whether the stored notebook lists exactly the files and facts of `want` (the fingerprint: manifest hash, every page's hash, every asset).
func Same(have, want inknotes.Notebook) bool {
	if have.Title != want.Title || have.PageCount != want.PageCount || have.CoverTone != want.CoverTone || have.ManifestHash != want.ManifestHash {
		return false
	}
	if len(have.Pages) != len(want.Pages) || len(have.Assets) != len(want.Assets) {
		return false
	}
	pages := map[string]string{}
	for _, p := range have.Pages {
		pages[p.ID] = p.Hash
	}
	for _, p := range want.Pages {
		if pages[p.ID] != p.Hash {
			return false
		}
	}
	assets := map[string]bool{}
	for _, a := range have.Assets {
		assets[a] = true
	}
	for _, a := range want.Assets {
		if !assets[a] {
			return false
		}
	}
	return true
}

// Backfiller plans and applies a backfill through the inknotes service.
type Backfiller struct {
	Svc    inknotes.Service
	Store  Store
	Update bool
	// OverwriteDeviceEdits lets Update replace a version edited on a device after the Goodnotes file (those edits are lost from the server's row).
	OverwriteDeviceEdits bool
}

// Plan reads the server's notebooks (one read, through the service's snapshot) and decides every package's action. It writes nothing.
func (b *Backfiller) Plan(ctx context.Context, pkgs []Package) ([]Plan, error) {
	snap, err := b.Svc.Pull(ctx, 0)
	if err != nil {
		return nil, fmt.Errorf("read the server's notebooks: %w", err)
	}
	live := map[string]inknotes.Notebook{}
	for _, n := range snap.Notebooks {
		live[n.ID] = n
	}
	deleted := map[string]bool{}
	for _, t := range snap.Deleted {
		deleted[t.ID] = true
	}
	plans := make([]Plan, 0, len(pkgs))
	for _, pkg := range pkgs {
		plan := Plan{Package: pkg}
		want := pkg.Notebook()
		switch have, ok := live[pkg.Meta.NotebookID]; {
		case deleted[pkg.Meta.NotebookID] && !ok:
			plan.Action = SkipDeleted
		case !ok:
			plan.Action = Insert
		case Same(have, want):
			plan.Action = SkipUnchanged
			plan.Existing = &have
		case b.Update && have.EditedAt.After(want.EditedAt) && !b.OverwriteDeviceEdits:
			// A device's edit carries the device's clock, later than the Goodnotes file's own time that every conversion of it carries.
			plan.Action = SkipEditedOnDevice
			plan.Existing = &have
		case b.Update:
			plan.Action = Update
			plan.Existing = &have
		default:
			plan.Action = SkipDiffers
			plan.Existing = &have
		}
		if plan.Writes() {
			if plan.Blobs, err = blobsOf(pkg); err != nil {
				return nil, err
			}
		}
		plans = append(plans, plan)
	}
	return plans, nil
}

// blobsOf names every object of a package by the inknotes blob keys (the same function the API's upload route uses).
func blobsOf(p Package) ([]Blob, error) {
	id := p.Meta.NotebookID
	var out []Blob
	add := func(kind, name, hash string, f File) error {
		key, contentType, want, err := inknotes.BlobKey(id, kind, name, hash)
		if err != nil {
			return err
		}
		if want != f.Hash {
			return fmt.Errorf("%s: its hash is not the one its key is named by", f.Path)
		}
		out = append(out, Blob{Key: key, ContentType: contentType, Path: f.Path, Size: f.Size, Hash: f.Hash})
		return nil
	}
	if err := add("manifest", p.Manifest.Hash, "", p.Manifest); err != nil {
		return nil, err
	}
	for _, f := range p.PageFiles {
		if err := add("page", f.ID, f.Hash, f); err != nil {
			return nil, err
		}
	}
	for _, f := range p.Assets {
		if err := add("asset", f.Hash, "", f); err != nil {
			return nil, err
		}
	}
	return out, nil
}

// Result is what applying one plan did.
type Result struct {
	Plan     Plan
	Uploaded int
	Revision int64
	Err      error
}

// Apply writes the plans that write: for each notebook its blobs first, then one push of its row (one transaction in the repository), so a row never lists
// an object that is not stored. A failure stops that notebook (no row) and goes on with the next. It returns every result.
func (b *Backfiller) Apply(ctx context.Context, plans []Plan) []Result {
	var out []Result
	for _, plan := range plans {
		r := Result{Plan: plan}
		if plan.Writes() {
			r.Uploaded, r.Revision, r.Err = b.write(ctx, plan)
		}
		out = append(out, r)
	}
	return out
}

func (b *Backfiller) write(ctx context.Context, plan Plan) (uploaded int, revision int64, err error) {
	for _, blob := range plan.Blobs {
		data, err := os.ReadFile(blob.Path)
		if err != nil {
			return uploaded, 0, err
		}
		if sum(data) != blob.Hash {
			return uploaded, 0, fmt.Errorf("%s changed while the backfill ran", blob.Path)
		}
		if err := b.Store.PutObject(ctx, blob.Key, data, blob.ContentType); err != nil {
			return uploaded, 0, err
		}
		uploaded++
	}
	nb := plan.Package.Notebook()
	if plan.Action == Update && plan.Existing != nil {
		nb.BaseRevision = plan.Existing.Revision
	}
	resp, err := b.Svc.Push(ctx, inknotes.PushRequest{ClientTime: plan.Package.EditedAt, Notebooks: []inknotes.Notebook{nb}})
	if err != nil {
		return uploaded, 0, err
	}
	if len(resp.Results) != 1 || resp.Results[0].Status != inknotes.StatusApplied {
		return uploaded, 0, fmt.Errorf("the server did not apply the notebook: %+v", resp.Results)
	}
	return uploaded, resp.Results[0].Revision, nil
}

// Summary counts the actions of plans.
func Summary(plans []Plan) map[Action]int {
	out := map[Action]int{}
	for _, p := range plans {
		out[p.Action]++
	}
	return out
}

// SortedActions lists the actions of a summary in a fixed order.
func SortedActions(m map[Action]int) []Action {
	var keys []Action
	for k := range m {
		keys = append(keys, k)
	}
	sort.Slice(keys, func(i, j int) bool { return keys[i] < keys[j] })
	return keys
}
