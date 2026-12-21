package inknotes

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
)

// The folder tree's rules and the sync of folders and notebooks together, against a real PostgreSQL (TEST_DATABASE_URL, see testPool).

type tree struct {
	t    *testing.T
	pool *pgxpool.Pool
	svc  Service
	clk  time.Time
}

func newTree(t *testing.T) *tree {
	pool := testPool(t)
	return &tree{t: t, pool: pool, svc: NewService(NewRepository(pool)), clk: t0}
}

func (tr *tree) tick() time.Time {
	tr.clk = tr.clk.Add(time.Minute)
	return tr.clk
}

func (tr *tree) folder(n int, parent *string, name string) Folder {
	return Folder{ID: fid(n), ParentID: parent, Name: name, CreatedAt: t0, EditedAt: tr.tick()}
}

func (tr *tree) pushFolders(fs ...Folder) []FolderResult {
	tr.t.Helper()
	r, err := tr.svc.Push(context.Background(), PushRequest{Folders: fs})
	if err != nil {
		tr.t.Fatalf("push folders: %v", err)
	}
	return r.FolderResults
}

func (tr *tree) pushOne(f Folder) FolderResult {
	tr.t.Helper()
	return tr.pushFolders(f)[0]
}

func (tr *tree) refuse(f Folder, why string) {
	tr.t.Helper()
	if _, err := tr.svc.Push(context.Background(), PushRequest{Folders: []Folder{f}}); err == nil {
		tr.t.Fatalf("%s: must be refused", why)
	}
}

func (tr *tree) book(n int, folder FolderRef, base int64) Notebook {
	return Notebook{ID: nid(n), Title: fmt.Sprintf("book %d", n), PageCount: 1, CoverTone: "dark", CreatedAt: t0, EditedAt: tr.tick(), BaseRevision: base, FolderID: folder}
}

func in(folder int) FolderRef { return FolderRef{Set: true, ID: ptr(fid(folder))} }

var topLevel = FolderRef{Set: true}

func (tr *tree) pushBook(n Notebook) PushResult {
	tr.t.Helper()
	r, err := tr.svc.Push(context.Background(), PushRequest{Notebooks: []Notebook{n}})
	if err != nil {
		tr.t.Fatalf("push notebook: %v", err)
	}
	return r.Results[0]
}

func (tr *tree) pull(since int64) PullResponse {
	tr.t.Helper()
	p, err := tr.svc.Pull(context.Background(), since)
	if err != nil {
		tr.t.Fatal(err)
	}
	return p
}

func (tr *tree) notebookFolder(n int) *string {
	tr.t.Helper()
	var f *string
	if err := tr.pool.QueryRow(context.Background(), `SELECT folder_id::text FROM ink_notebooks WHERE id = $1`, nid(n)).Scan(&f); err != nil {
		tr.t.Fatal(err)
	}
	return f
}

func (tr *tree) names(parent *string) []string {
	tr.t.Helper()
	rows, err := tr.pool.Query(context.Background(), `SELECT name FROM ink_folders WHERE parent_id IS NOT DISTINCT FROM $1::uuid AND deleted_at IS NULL ORDER BY name`, parent)
	if err != nil {
		tr.t.Fatal(err)
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			tr.t.Fatal(err)
		}
		out = append(out, n)
	}
	return out
}

func eq(t testing.TB, got, want any, what string) {
	t.Helper()
	if fmt.Sprint(got) != fmt.Sprint(want) {
		t.Fatalf("%s: got %v, want %v", what, got, want)
	}
}

func TestFoldersAndNotebooksArriveInOnePull(t *testing.T) {
	tr := newTree(t)
	rs := tr.pushFolders(tr.folder(1, nil, "math117"), tr.folder(2, ptr(fid(1)), "Problem Sets"))
	eq(t, rs[0].Status+rs[1].Status, "appliedapplied", "folders applied")
	nb := tr.pushBook(tr.book(1, in(2), 0))
	eq(t, nb.FolderID != nil && *nb.FolderID == fid(2), true, "the push says where it stored the notebook")

	p := tr.pull(0)
	eq(t, len(p.Folders)+len(p.Notebooks), 3, "everything arrives")
	eq(t, p.Folders[1].ParentID != nil && *p.Folders[1].ParentID == fid(1), true, "the child points at its parent")
	eq(t, p.Notebooks[0].FolderID.ID != nil && *p.Notebooks[0].FolderID.ID == fid(2), true, "the notebook is in the child")
	eq(t, p.Revision, nb.Revision, "one cursor covers both tables")
	eq(t, len(tr.pull(p.Revision).Folders), 0, "nothing after the cursor")

	snap, _ := tr.svc.Snapshot(context.Background())
	eq(t, len(snap.Folders), 2, "a snapshot lists the folders")
}

func TestPushingTheSameFolderAgainIsANoOp(t *testing.T) {
	tr := newTree(t)
	f := tr.folder(1, nil, "Same")
	first := tr.pushOne(f)
	before := tr.pull(0).Revision
	again := tr.pushOne(f)
	eq(t, again.Status+fmt.Sprintf("%v%v", again.Conflict, again.Server == nil), "appliedfalsetrue", "a repeat is applied, no conflict, nothing adjusted")
	eq(t, again.Revision, first.Revision, "same revision")
	eq(t, tr.pull(0).Revision, before, "the server spent no revision")
	other := f
	other.EditedAt = f.EditedAt.Add(time.Hour)
	other.CreatedAt = f.CreatedAt.Add(time.Hour)
	eq(t, tr.pushOne(other).Revision, first.Revision, "a repeat with another clock is still nothing")
}

var treeRules = []struct {
	name string
	run  func(tr *tree)
}{
	{"a parent that does not exist is refused", func(tr *tree) { tr.refuse(tr.folder(1, ptr(fid(99)), "x"), "missing parent") }},
	{"a cycle is never stored: the move loses, the rename applies, and the device is told where the folder stays", func(tr *tree) {
		tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, ptr(fid(1)), "b"), tr.folder(3, ptr(fid(2)), "c"))
		f := tr.folder(1, ptr(fid(3)), "a renamed")
		f.BaseRevision = tr.pull(0).Folders[0].Revision
		res := tr.pushOne(f)
		eq(tr.t, res.Status, StatusApplied, "a under its own grandchild: not a failed push")
		eq(tr.t, res.Server != nil && res.Server.ParentID == nil && res.Server.Name == "a renamed", true, "stays at the top, renamed, and says so")
		eq(tr.t, tr.names(nil), "[a renamed]", "stored")
		tr.refuse(tr.folder(2, ptr(fid(2)), "b"), "a folder in itself")
	}},
	{"names are unique among siblings whatever the case: the second gets a suffix", func(tr *tree) {
		rs := tr.pushFolders(tr.folder(1, nil, "Notes"), tr.folder(2, nil, "notes"), tr.folder(3, nil, "NOTES"))
		eq(tr.t, rs[0].Server == nil, true, "first keeps its name")
		eq(tr.t, rs[1].Server != nil && rs[1].Server.Name == "notes 2", true, "second is suffixed and told")
		eq(tr.t, rs[2].Server != nil && rs[2].Server.Name == "NOTES 3", true, "third")
		eq(tr.t, tr.names(nil), "[NOTES 3 Notes notes 2]", "stored")
	}},
	{"the same name in different folders is fine, and a deleted folder frees its name", func(tr *tree) {
		tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, nil, "b"), tr.folder(3, ptr(fid(1)), "x"), tr.folder(4, ptr(fid(2)), "x"))
		eq(tr.t, tr.names(ptr(fid(1))), "[x]", "x under a")
		del := tr.folder(3, ptr(fid(1)), "x")
		del.Deleted, del.BaseRevision = true, tr.revisionOf(3)
		tr.pushOne(del)
		r := tr.pushOne(tr.folder(5, ptr(fid(1)), "x"))
		eq(tr.t, r.Server == nil, true, "x is free again")
	}},
	{"a rename onto a sibling's name gets a suffix, a rename to its own name (other case) does not", func(tr *tree) {
		tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, nil, "b"))
		r := tr.folder(2, nil, "A")
		r.BaseRevision = tr.revisionOf(2)
		res := tr.pushOne(r)
		eq(tr.t, res.Server != nil && res.Server.Name == "A 2", true, "taken by a")
		s := tr.folder(1, nil, "A")
		s.BaseRevision = tr.revisionOf(1)
		eq(tr.t, tr.pushOne(s).Server == nil, true, "own name in another case")
	}},
	{"the tree is at most 32 levels deep", func(tr *tree) {
		var parent *string
		for i := 1; i <= 32; i++ {
			r := tr.pushOne(tr.folder(i, parent, fmt.Sprintf("l%d", i)))
			eq(tr.t, r.Status, StatusApplied, "level")
			parent = ptr(fid(i))
		}
		tr.refuse(tr.folder(33, parent, "too deep"), "33rd level")
		tr.pushOne(tr.folder(40, nil, "loose"))
		moved := tr.folder(1, ptr(fid(40)), "l1")
		moved.BaseRevision = tr.revisionOf(1)
		res := tr.pushOne(moved)
		eq(tr.t, res.Server != nil && res.Server.ParentID == nil, true, "moving a 32-level subtree under another folder: the move loses, l1 stays at the top")
		eq(tr.t, tr.names(ptr(fid(40))), "[]", "nothing went under loose")
	}},
	{"a push of a folder under a parent another device deleted lands above it", func(tr *tree) {
		tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, ptr(fid(1)), "b"))
		del := tr.folder(2, ptr(fid(1)), "b")
		del.Deleted, del.BaseRevision = true, tr.revisionOf(2)
		tr.pushOne(del)
		res := tr.pushOne(tr.folder(3, ptr(fid(2)), "c"))
		eq(tr.t, res.Server != nil && res.Server.ParentID != nil && *res.Server.ParentID == fid(1), true, "went to a")
	}},
	{"last writer wins on a rename", func(tr *tree) {
		tr.pushOne(tr.folder(1, nil, "start"))
		base := tr.revisionOf(1)
		late := tr.folder(1, nil, "later")
		late.BaseRevision = base
		tr.pushOne(late)
		stale := Folder{ID: fid(1), Name: "stale", CreatedAt: t0, EditedAt: t0.Add(time.Second), BaseRevision: base}
		res := tr.pushOne(stale)
		eq(tr.t, res.Status+fmt.Sprintf("%v%v", res.Conflict, res.Server != nil && res.Server.Name == "later"), "rejectedtruetrue", "the earlier edit loses and learns the winner")
		winner := tr.folder(1, nil, "even later")
		winner.BaseRevision = base
		res = tr.pushOne(winner)
		eq(tr.t, res.Status+fmt.Sprint(res.Conflict), "appliedtrue", "a later edit from the old base wins")
	}},
}

func (tr *tree) revisionOf(n int) int64 {
	tr.t.Helper()
	var rev int64
	if err := tr.pool.QueryRow(context.Background(), `SELECT sync_revision FROM ink_folders WHERE id = $1`, fid(n)).Scan(&rev); err != nil {
		tr.t.Fatal(err)
	}
	return rev
}

func TestTreeRules(t *testing.T) {
	for _, c := range treeRules {
		t.Run(c.name, func(t *testing.T) { c.run(newTree(t)) })
	}
}

func TestTheDatabaseItselfRefusesTwoLiveSiblingsWithOneName(t *testing.T) {
	tr := newTree(t)
	ctx := context.Background()
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, 'Top')`, fid(1)); err != nil {
		t.Fatal(err)
	}
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, 'top')`, fid(2)); err == nil {
		t.Fatal("two root folders with one name (a NULL parent is one sibling group)")
	}
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, '')`, fid(3)); err == nil {
		t.Fatal("an empty name")
	}
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, $2)`, fid(3), strings.Repeat("x", 201)); err == nil {
		t.Fatal("a name over 200 characters")
	}
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, parent_id, name) VALUES ($1, $1, 'self')`, fid(3)); err == nil {
		t.Fatal("a folder as its own parent")
	}
}

func TestNotebooksMoveBetweenFoldersAndAnOlderBuildDoesNotUndoIt(t *testing.T) {
	tr := newTree(t)
	tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, nil, "b"))
	r := tr.pushBook(tr.book(1, in(1), 0))
	eq(t, *tr.notebookFolder(1), fid(1), "created in a")

	r = tr.pushBook(tr.book(1, in(2), r.Revision))
	eq(t, *tr.notebookFolder(1), fid(2), "moved to b")

	// An older build pushes the notebook without any folder field: the folder stays.
	oldBuild := tr.book(1, FolderRef{}, r.Revision)
	oldBuild.Title = "renamed by an older build"
	r = tr.pushBook(oldBuild)
	eq(t, *tr.notebookFolder(1), fid(2), "absent folderId leaves it alone")
	eq(t, tr.pull(0).Notebooks[0].Title, "renamed by an older build", "and the rest of the push applied")

	r = tr.pushBook(tr.book(1, topLevel, r.Revision))
	eq(t, tr.notebookFolder(1) == nil, true, "null moves it to the top")

	missing := tr.book(1, in(77), r.Revision)
	if _, err := tr.svc.Push(context.Background(), PushRequest{Notebooks: []Notebook{missing}}); err == nil {
		t.Fatal("a notebook in a folder that does not exist must be refused")
	}
	eq(t, tr.notebookFolder(1) == nil, true, "and nothing changed")
}

func TestDeletingAFolderMovesItsContentsUpInOneStep(t *testing.T) {
	tr := newTree(t)
	tr.pushFolders(tr.folder(1, nil, "top"), tr.folder(2, ptr(fid(1)), "mid"), tr.folder(3, ptr(fid(2)), "leaf"), tr.folder(4, ptr(fid(1)), "leaf"))
	tr.pushBook(tr.book(1, in(2), 0))
	tr.pushBook(tr.book(2, in(3), 0))
	cursor := tr.pull(0).Revision

	del := Folder{ID: fid(2), Name: "mid", EditedAt: tr.tick(), Deleted: true, BaseRevision: tr.revisionOf(2)}
	res := tr.pushOne(del)
	eq(t, res.Status, StatusApplied, "delete applied")

	eq(t, *tr.notebookFolder(1), fid(1), "its notebook goes to its parent")
	eq(t, *tr.notebookFolder(2), fid(3), "a deeper notebook stays in its folder")
	eq(t, tr.names(ptr(fid(1))), "[leaf leaf 2]", "its subfolder goes up; the name taken by a sibling gets a suffix")

	p := tr.pull(cursor)
	eq(t, len(p.DeletedFolders), 1, "one tombstone")
	eq(t, len(p.Notebooks), 1, "the moved notebook is delivered with it (it has a revision of its own)")
	eq(t, len(p.Folders), 1, "and the moved subfolder")
	eq(t, p.Notebooks[0].ID, nid(1), "the moved notebook")

	again := tr.pushOne(del)
	eq(t, again.Revision, res.Revision, "deleting twice is nothing")
}

func TestDeletingAFolderWithItsContents(t *testing.T) {
	tr := newTree(t)
	tr.pushFolders(tr.folder(1, nil, "keep"), tr.folder(2, nil, "gone"), tr.folder(3, ptr(fid(2)), "sub"), tr.folder(4, ptr(fid(3)), "subsub"))
	tr.pushBook(tr.book(1, in(2), 0))
	tr.pushBook(tr.book(2, in(4), 0))
	tr.pushBook(tr.book(3, in(1), 0))
	cursor := tr.pull(0).Revision

	tr.pushOne(Folder{ID: fid(2), Name: "gone", EditedAt: tr.tick(), Deleted: true, DeleteContents: true, BaseRevision: tr.revisionOf(2)})

	p := tr.pull(cursor)
	eq(t, len(p.DeletedFolders), 3, "the folder and both subfolders")
	eq(t, len(p.Deleted), 2, "both notebooks inside, at any depth")
	eq(t, len(p.Notebooks)+len(p.Folders), 0, "nothing live changed")
	snap, _ := tr.svc.Snapshot(context.Background())
	eq(t, len(snap.Folders)+len(snap.Notebooks), 2, "keep and its notebook remain")
}

func TestANotebookPushedIntoAFolderDeletedMeanwhileGoesToTheNearestOneStillThere(t *testing.T) {
	tr := newTree(t)
	tr.pushFolders(tr.folder(1, nil, "a"), tr.folder(2, ptr(fid(1)), "b"))
	tr.pushOne(Folder{ID: fid(2), Name: "b", EditedAt: tr.tick(), Deleted: true, BaseRevision: tr.revisionOf(2)})
	r := tr.pushBook(tr.book(1, in(2), 0))
	eq(t, *r.FolderID, fid(1), "told where it went")
	eq(t, *tr.notebookFolder(1), fid(1), "stored in a")
}

func TestPullNeverSkipsAFolderWriteInFlightAndNeverDeadlocksWithFolderDeletes(t *testing.T) {
	tr := newTree(t)
	ctx := context.Background()
	slow, err := tr.pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer slow.Rollback(ctx)
	if _, err := slow.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, 'slow')`, fid(1)); err != nil {
		t.Fatal(err)
	}
	if _, err := tr.pool.Exec(ctx, `INSERT INTO ink_folders (id, name) VALUES ($1, 'fast')`, fid(2)); err != nil {
		t.Fatal(err)
	}
	done := make(chan PullResponse, 1)
	go func() { done <- tr.pull(0) }()
	select {
	case <-done:
		t.Fatal("the pull answered while a folder write was in flight")
	case <-time.After(300 * time.Millisecond):
	}
	if err := slow.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	p := <-done
	eq(t, len(p.Folders), 2, "both folders, cursor not past either")

	// Folder deletes, notebook pushes into the folder and pulls at once: any lock-order mistake is a deadlock error here.
	var wg sync.WaitGroup
	errs := make(chan error, 200)
	for round := 0; round < 12; round++ {
		base := 100 + round*10
		tr.pushFolders(tr.folder(base, nil, fmt.Sprintf("r%d", round)))
		wg.Add(3)
		go func() {
			defer wg.Done()
			_, err := tr.svc.Push(ctx, PushRequest{Folders: []Folder{{ID: fid(base), Name: fmt.Sprintf("r%d", round), EditedAt: t0.Add(24 * time.Hour), Deleted: true, BaseRevision: tr.revisionOf(base)}}})
			errs <- err
		}()
		go func() {
			defer wg.Done()
			_, err := tr.svc.Push(ctx, PushRequest{Notebooks: []Notebook{{ID: nid(base), Title: "x", PageCount: 1, CoverTone: "dark", EditedAt: t0.Add(time.Hour), FolderID: FolderRef{Set: true, ID: ptr(fid(base))}}}})
			errs <- err
		}()
		go func() {
			defer wg.Done()
			_, err := tr.svc.Pull(ctx, 0)
			errs <- err
		}()
	}
	wg.Wait()
	close(errs)
	for err := range errs {
		if err != nil {
			t.Fatalf("concurrent folder delete, notebook push and pull: %v", err)
		}
	}
	var stranded int
	if err := tr.pool.QueryRow(ctx, `SELECT count(*) FROM ink_notebooks n JOIN ink_folders f ON f.id = n.folder_id WHERE n.deleted_at IS NULL AND f.deleted_at IS NOT NULL`).Scan(&stranded); err != nil || stranded != 0 {
		t.Fatalf("a live notebook is left in a deleted folder: %d %v", stranded, err)
	}
}

// Two devices, offline, move two folders under each other: A puts X under Y, B puts Y under X. Both pushes arrive at once. The server must
// never store a cycle, and neither push may fail: a failed folder push is re-sent on every sync, so a 400 would stop that device's sync for good.
// The move that arrives second loses (its folder stays where the server has it) and the device is told where the folder is.
func TestOppositeMovesAtOnceNeverMakeACycleAndNeverFailThePush(t *testing.T) {
	tr := newTree(t)
	ctx := context.Background()
	for round := 0; round < 20; round++ {
		x, y := 200+round*2, 201+round*2
		tr.pushFolders(tr.folder(x, nil, fmt.Sprintf("x%d", round)), tr.folder(y, nil, fmt.Sprintf("y%d", round)))
		xUnderY := Folder{ID: fid(x), ParentID: ptr(fid(y)), Name: fmt.Sprintf("x%d", round), EditedAt: tr.tick(), BaseRevision: tr.revisionOf(x)}
		yUnderX := Folder{ID: fid(y), ParentID: ptr(fid(x)), Name: fmt.Sprintf("y%d", round), EditedAt: tr.tick(), BaseRevision: tr.revisionOf(y)}
		results := make(chan FolderResult, 2)
		errs := make(chan error, 2)
		var wg sync.WaitGroup
		for _, f := range []Folder{xUnderY, yUnderX} {
			wg.Add(1)
			go func(f Folder) {
				defer wg.Done()
				r, err := tr.svc.Push(ctx, PushRequest{Folders: []Folder{f}})
				if err != nil {
					errs <- err
					return
				}
				results <- r.FolderResults[0]
			}(f)
		}
		wg.Wait()
		close(errs)
		close(results)
		for err := range errs {
			t.Fatalf("round %d: a push failed: %v", round, err)
		}
		told := 0
		for r := range results {
			if r.Server != nil && r.Server.ParentID == nil {
				told++
			}
		}
		eq(t, told, 1, fmt.Sprintf("round %d: exactly one move lost and its device is told the folder stays at the top", round))
	}
	var cycles int
	if err := tr.pool.QueryRow(ctx, `
		WITH RECURSIVE up AS (
			SELECT id AS start, parent_id, 1 AS depth FROM ink_folders
			UNION ALL
			SELECT up.start, f.parent_id, up.depth + 1 FROM ink_folders f JOIN up ON f.id = up.parent_id WHERE up.depth < 64
		)
		SELECT count(DISTINCT start) FROM up WHERE parent_id = start`).Scan(&cycles); err != nil {
		t.Fatal(err)
	}
	eq(t, cycles, 0, "folders in a cycle")
}

// What the Goodnotes backfill (#160) relies on: it pushes its tree with v5 ids, baseRevision 0 and an editedAt taken from its source, on every run. A
// rerun writes nothing; after the owner renamed or moved one of its folders on the iPad, a rerun with that same editedAt loses and undoes nothing.
func TestABackfillRerunNeverUndoesTheOwnersRenameOrMove(t *testing.T) {
	tr := newTree(t)
	source := t0.Add(-24 * time.Hour)
	course := Folder{ID: fid(1), Name: "math117", CreatedAt: source, EditedAt: source}
	sets := Folder{ID: fid(2), ParentID: ptr(fid(1)), Name: "Problem Sets", CreatedAt: source, EditedAt: source}
	tr.pushFolders(course, sets)
	rerun := tr.pushFolders(course, sets)
	eq(t, rerun[0].Status+rerun[1].Status, "appliedapplied", "a rerun is a no-op")

	renamed := Folder{ID: fid(2), ParentID: nil, Name: "Sets", CreatedAt: source, EditedAt: tr.tick(), BaseRevision: tr.revisionOf(2)}
	tr.pushOne(renamed)
	before := tr.pull(0).Revision
	again := tr.pushFolders(course, sets)
	eq(t, again[1].Status, StatusRejected, "the backfill's older edit loses")
	eq(t, again[1].Server != nil && again[1].Server.Name == "Sets" && again[1].Server.ParentID == nil, true, "and is told the owner's version")
	eq(t, tr.names(nil), "[Sets math117]", "the owner's rename and move stand")
	eq(t, tr.pull(0).Revision, before, "nothing written")
}
