package inknotes

import (
	"context"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"
)

var (
	t0 = time.Date(2026, 12, 1, 10, 0, 0, 0, time.UTC)
	id = "11111111-1111-4111-8111-111111111111"
)

func notebook(base int64, edited time.Time) Notebook {
	return Notebook{ID: id, Title: "n", PageCount: 1, CoverTone: "dark", CreatedAt: t0, EditedAt: edited, BaseRevision: base}
}

func TestDecide(t *testing.T) {
	stored := func(rev int64, edited time.Time, deleted bool) *Stored {
		return &Stored{Notebook: Notebook{ID: id, Revision: rev, EditedAt: edited}, Deleted: deleted}
	}
	cases := []struct {
		name     string
		existing *Stored
		in       Notebook
		want     Decision
	}{
		{"first push creates", nil, notebook(0, t0), Decision{ActionWrite, false}},
		{"delete of an unknown notebook is nothing", nil, func() Notebook { n := notebook(0, t0); n.Deleted = true; return n }(), Decision{ActionNone, false}},
		{"base is current: wins", stored(5, t0, false), notebook(5, t0.Add(-time.Hour)), Decision{ActionWrite, false}},
		{"another device changed it, mine is later: wins with a conflict", stored(6, t0, false), notebook(5, t0.Add(time.Minute)), Decision{ActionWrite, true}},
		{"another device changed it, mine is earlier: rejected", stored(6, t0, false), notebook(5, t0.Add(-time.Minute)), Decision{ActionReject, true}},
		{"a tie goes to the server", stored(6, t0, false), notebook(5, t0), Decision{ActionReject, true}},
		{"a device that never saw it, pushing the same id: conflict", stored(6, t0, false), notebook(0, t0.Add(time.Second)), Decision{ActionWrite, true}},
		{"a delete over a deleted row is nothing", stored(6, t0, true), func() Notebook { n := notebook(3, t0); n.Deleted = true; return n }(), Decision{ActionNone, false}},
		{"an edit after another device deleted it, later: revives", stored(6, t0, true), notebook(5, t0.Add(time.Minute)), Decision{ActionWrite, true}},
		{"an edit after another device deleted it, earlier: rejected", stored(6, t0, true), notebook(5, t0.Add(-time.Minute)), Decision{ActionReject, true}},
		{"a delete of a notebook edited elsewhere, later: deletes", stored(6, t0, false), func() Notebook { n := notebook(5, t0.Add(time.Minute)); n.Deleted = true; return n }(), Decision{ActionWrite, true}},
	}
	for _, c := range cases {
		if got := Decide(c.existing, c.in); got != c.want {
			t.Errorf("%s: got %+v, want %+v", c.name, got, c.want)
		}
	}
}

func TestValidate(t *testing.T) {
	good := func() Notebook {
		n := notebook(0, t0)
		n.ID = strings.ToUpper(id)
		n.Pages = []PageRef{{ID: id, Hash: strings.Repeat("a", 64)}}
		return n
	}
	n := good()
	if err := Validate(&n); err != nil {
		t.Fatal(err)
	}
	if n.ID != id || n.Assets == nil {
		t.Fatalf("ids are lower-cased and nil lists made empty: %+v", n)
	}
	bad := map[string]func(*Notebook){
		"id":       func(n *Notebook) { n.ID = "../x" },
		"tone":     func(n *Notebook) { n.CoverTone = "red" },
		"hash":     func(n *Notebook) { n.Pages[0].Hash = "zz" },
		"page id":  func(n *Notebook) { n.Pages[0].ID = "nope" },
		"asset":    func(n *Notebook) { n.Assets = []string{"x/../y"} },
		"manifest": func(n *Notebook) { n.ManifestHash = "short" },
		"pages":    func(n *Notebook) { n.PageCount = -1 },
		"title":    func(n *Notebook) { n.Title = strings.Repeat("x", 501) },
	}
	for name, mutate := range bad {
		n := good()
		mutate(&n)
		if err := Validate(&n); err == nil {
			t.Errorf("%s: must be refused", name)
		}
	}
}

func TestBlobKey(t *testing.T) {
	hash := strings.Repeat("b", 64)
	for _, c := range []struct{ kind, name, hash, want, wantHash string }{
		{"manifest", hash, "", "inknotes/" + id + "/manifests/" + hash + ".rinkm", hash},
		{"cover", "", "", "inknotes/" + id + "/cover.png", ""},
		{"page", id, strings.ToUpper(hash), "inknotes/" + id + "/pages/" + id + "/" + hash + ".rinkp", hash},
		{"asset", hash, "", "inknotes/" + id + "/assets/" + hash + ".img", hash},
	} {
		got, _, want, err := BlobKey(strings.ToUpper(id), c.kind, c.name, c.hash)
		if err != nil || got != c.want || want != c.wantHash {
			t.Errorf("%s: %q %q %v, want %q %q", c.kind, got, want, err, c.want, c.wantHash)
		}
	}
	for _, c := range []struct{ id, kind, name, hash string }{
		{id, "page", "../../hnotes/x", hash}, {id, "page", id, ""}, {id, "page", id, "abc"}, {id, "page", "", hash},
		{id, "asset", "abc", ""}, {id, "asset", hash, hash}, {id, "manifest", "", ""}, {id, "manifest", "abc", ""},
		{id, "cover", hash, ""}, {id, "other", "", ""}, {"hnotes/x", "manifest", hash, ""},
	} {
		if _, _, _, err := BlobKey(c.id, c.kind, c.name, c.hash); err == nil {
			t.Errorf("%+v must be refused", c)
		}
	}
}

// memoryRepo is the repository's contract in memory: the same rules the SQL applies.
type memoryRepo struct {
	mu      sync.Mutex
	rev     int64
	rows    map[string]*Stored
	folders map[string]*StoredFolder
}

func newMemoryRepo() *memoryRepo {
	return &memoryRepo{rows: map[string]*Stored{}, folders: map[string]*StoredFolder{}}
}

func (m *memoryRepo) Apply(ctx context.Context, in Notebook, decide func(existing *Stored) Decision) (PushResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	existing := m.rows[in.ID]
	d := decide(existing)
	res := PushResult{ID: in.ID, Status: StatusApplied, Conflict: d.Conflict}
	switch d.Action {
	case ActionNone:
		if existing != nil {
			res.Revision = existing.Revision
		}
	case ActionReject:
		res.Status, res.Revision = StatusRejected, existing.Revision
		copy := existing.Notebook
		copy.Deleted = existing.Deleted
		res.Server = &copy
	case ActionWrite:
		if d.Conflict && existing != nil && !existing.Deleted {
			replaced := existing.Notebook
			res.Server = &replaced
		}
		m.rev++
		if existing != nil && in.Deleted {
			existing.Deleted, existing.EditedAt, existing.Revision = true, in.EditedAt, m.rev
		} else {
			row := Stored{Notebook: in, Deleted: false}
			row.Revision = m.rev
			row.Notebook.Deleted = false
			if existing != nil {
				row.CreatedAt = existing.CreatedAt
			}
			m.rows[in.ID] = &row
			if in.Deleted {
				m.rows[in.ID].Deleted = true
			}
		}
		res.Revision = m.rev
	}
	return res, nil
}

func (m *memoryRepo) ApplyFolder(ctx context.Context, in Folder, decide func(existing *StoredFolder) Decision) (FolderResult, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	existing := m.folders[in.ID]
	d := decide(existing)
	res := FolderResult{ID: in.ID, Status: StatusApplied, Conflict: d.Conflict}
	switch d.Action {
	case ActionNone:
		if existing != nil {
			res.Revision = existing.Revision
		}
	case ActionReject:
		res.Status, res.Revision = StatusRejected, existing.Revision
		server := existing.Folder
		server.Deleted = existing.Deleted
		res.Server = &server
	case ActionWrite:
		m.rev++
		row := StoredFolder{Folder: in, Deleted: in.Deleted}
		row.Revision = m.rev
		row.Folder.Deleted = false
		m.folders[in.ID] = &row
		res.Revision = m.rev
	}
	return res, nil
}

func (m *memoryRepo) Changes(ctx context.Context, since int64) (ChangeSet, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := ChangeSet{Highest: m.rev}
	for _, r := range m.rows {
		if r.Revision <= since {
			continue
		}
		if r.Deleted {
			out.Deleted = append(out.Deleted, Tombstone{ID: r.ID, Revision: r.Revision, EditedAt: r.EditedAt})
		} else {
			out.Notebooks = append(out.Notebooks, r.Notebook)
		}
	}
	for _, f := range m.folders {
		if f.Revision <= since {
			continue
		}
		if f.Deleted {
			out.DeletedFolders = append(out.DeletedFolders, Tombstone{ID: f.ID, Revision: f.Revision, EditedAt: f.EditedAt})
		} else {
			out.Folders = append(out.Folders, f.Folder)
		}
	}
	sort.Slice(out.Notebooks, func(i, j int) bool { return out.Notebooks[i].Revision < out.Notebooks[j].Revision })
	sort.Slice(out.Folders, func(i, j int) bool { return out.Folders[i].Revision < out.Folders[j].Revision })
	return out, nil
}

func TestPushPullTwoDevices(t *testing.T) {
	ctx := context.Background()
	svc := NewService(newMemoryRepo())

	// Device A creates a notebook; device B pulls it.
	a := notebook(0, t0)
	a.Title = "from A"
	resp, err := svc.Push(ctx, PushRequest{Notebooks: []Notebook{a}})
	if err != nil || resp.Results[0].Status != StatusApplied || resp.Results[0].Revision != 1 {
		t.Fatalf("push: %+v %v", resp, err)
	}
	pull, _ := svc.Pull(ctx, 0)
	if len(pull.Notebooks) != 1 || pull.Notebooks[0].Title != "from A" || pull.Revision != 1 {
		t.Fatalf("pull: %+v", pull)
	}

	// B edits from revision 1 and wins; A, still on revision 1 with an earlier clock, is rejected (and told the server's row).
	b := notebook(1, t0.Add(time.Hour))
	b.Title = "from B"
	if r, _ := svc.Push(ctx, PushRequest{Notebooks: []Notebook{b}}); r.Results[0].Status != StatusApplied || r.Results[0].Conflict {
		t.Fatalf("B: %+v", r)
	}
	a2 := notebook(1, t0.Add(time.Minute))
	a2.Title = "A again"
	r, _ := svc.Push(ctx, PushRequest{Notebooks: []Notebook{a2}})
	if res := r.Results[0]; res.Status != StatusRejected || !res.Conflict || res.Server == nil || res.Server.Title != "from B" {
		t.Fatalf("A must lose to the later edit: %+v", res)
	}

	// B deletes; a device pulling after revision 2 sees the tombstone, and a snapshot has nothing.
	del := notebook(2, t0.Add(2*time.Hour))
	del.Deleted = true
	if r, _ := svc.Push(ctx, PushRequest{Notebooks: []Notebook{del}}); r.Results[0].Status != StatusApplied {
		t.Fatalf("delete: %+v", r)
	}
	pull, _ = svc.Pull(ctx, 2)
	if len(pull.Notebooks) != 0 || len(pull.Deleted) != 1 || pull.Deleted[0].ID != id || pull.Revision != 3 || !pull.Deleted[0].EditedAt.Equal(t0.Add(2*time.Hour)) {
		t.Fatalf("tombstone pull: %+v", pull)
	}
	snap, _ := svc.Snapshot(ctx)
	if len(snap.Notebooks) != 0 || len(snap.Deleted) != 0 {
		t.Fatalf("snapshot of a deleted notebook: %+v", snap)
	}
	// Nothing new: the cursor does not go back.
	pull, _ = svc.Pull(ctx, 99)
	if pull.Revision != 99 {
		t.Fatalf("cursor %d", pull.Revision)
	}
}

func TestPushRefusesBadInput(t *testing.T) {
	svc := NewService(newMemoryRepo())
	bad := notebook(0, time.Time{})
	if _, err := svc.Push(context.Background(), PushRequest{Notebooks: []Notebook{bad}}); err == nil {
		t.Fatal("a push without editedAt must be refused")
	}
	if _, err := svc.Push(context.Background(), PushRequest{Notebooks: make([]Notebook, maxPushSize+1)}); err == nil {
		t.Fatal("too many notebooks must be refused")
	}
}
