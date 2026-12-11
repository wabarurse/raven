package inknotes

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// The SQL repository against a real PostgreSQL, when TEST_DATABASE_URL is set (a superuser URL of a
// throwaway server: each test creates and drops its own database).
func testPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for the PostgreSQL ink notebook checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_ink_test_%d", time.Now().UnixNano())
	if _, err = admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	parsed, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	parsed.Path = "/" + name
	t.Cleanup(func() {
		if _, err := admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); err != nil {
			t.Error(err)
		}
		admin.Close()
	})
	if err = shared.RunMigrations(parsed.String()); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, parsed.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func TestPostgresPushPullAndConflicts(t *testing.T) {
	ctx := context.Background()
	pool := testPool(t)
	svc := NewService(NewRepository(pool))
	hash := "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

	a := notebook(0, t0)
	a.Title = "first"
	a.Pages = []PageRef{{ID: id, Hash: hash}}
	a.Assets = []string{hash}
	a.ManifestHash = hash
	r, err := svc.Push(ctx, PushRequest{Notebooks: []Notebook{a}})
	if err != nil || r.Results[0].Status != StatusApplied {
		t.Fatalf("create: %+v %v", r, err)
	}
	rev1 := r.Results[0].Revision

	pull, err := svc.Pull(ctx, 0)
	if err != nil || len(pull.Notebooks) != 1 {
		t.Fatalf("pull: %+v %v", pull, err)
	}
	got := pull.Notebooks[0]
	if got.Title != "first" || len(got.Pages) != 1 || got.Pages[0].Hash != hash || got.Assets[0] != hash || got.Revision != rev1 {
		t.Fatalf("round trip: %+v", got)
	}

	// An edit from the current revision, then a stale one that is earlier: rejected, nothing changes.
	b := notebook(rev1, t0.Add(time.Hour))
	b.Title = "second"
	r, _ = svc.Push(ctx, PushRequest{Notebooks: []Notebook{b}})
	rev2 := r.Results[0].Revision
	if r.Results[0].Status != StatusApplied || rev2 <= rev1 {
		t.Fatalf("edit: %+v", r)
	}
	stale := notebook(rev1, t0.Add(time.Minute))
	stale.Title = "stale"
	r, _ = svc.Push(ctx, PushRequest{Notebooks: []Notebook{stale}})
	if res := r.Results[0]; res.Status != StatusRejected || !res.Conflict || res.Server.Title != "second" {
		t.Fatalf("stale: %+v", res)
	}
	// A stale one that is later wins.
	later := notebook(rev1, t0.Add(2*time.Hour))
	later.Title = "later"
	r, _ = svc.Push(ctx, PushRequest{Notebooks: []Notebook{later}})
	if res := r.Results[0]; res.Status != StatusApplied || !res.Conflict || res.Server == nil || res.Server.Title != "second" || res.Server.Revision != rev2 {
		t.Fatalf("later: the push applies and hands back the row it replaced (kept as a copy by the device): %+v", res)
	}

	// Delete: gone from a snapshot, a tombstone for a pull, and a later push revives it.
	cur := r.Results[0].Revision
	del := notebook(cur, t0.Add(3*time.Hour))
	del.Deleted = true
	r, _ = svc.Push(ctx, PushRequest{Notebooks: []Notebook{del}})
	if r.Results[0].Status != StatusApplied {
		t.Fatalf("delete: %+v", r)
	}
	snap, _ := svc.Snapshot(ctx)
	if len(snap.Notebooks) != 0 {
		t.Fatalf("snapshot lists a deleted notebook: %+v", snap)
	}
	pull, _ = svc.Pull(ctx, cur)
	if len(pull.Deleted) != 1 || !pull.Deleted[0].EditedAt.Equal(t0.Add(3*time.Hour)) || len(pull.Notebooks) != 0 || pull.Revision != r.Results[0].Revision {
		t.Fatalf("tombstone: %+v", pull)
	}
	revive := notebook(r.Results[0].Revision, t0.Add(4*time.Hour))
	revive.Title = "back"
	r, _ = svc.Push(ctx, PushRequest{Notebooks: []Notebook{revive}})
	snap, _ = svc.Snapshot(ctx)
	if r.Results[0].Status != StatusApplied || len(snap.Notebooks) != 1 || snap.Notebooks[0].Title != "back" {
		t.Fatalf("revive: %+v %+v", r, snap)
	}

	// ravenh's tables are untouched.
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM hnotes`).Scan(&n); err != nil || n != 0 {
		t.Fatalf("hnotes: %d %v", n, err)
	}
}

// A push that took a lower revision but commits after a higher one is never skipped: the pull waits for writers in flight, so the cursor
// it hands out never passes a change the device has not been given.
func TestPostgresPullNeverSkipsAWriteStillInFlight(t *testing.T) {
	ctx := context.Background()
	pool := testPool(t)
	svc := NewService(NewRepository(pool))
	slow, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer slow.Rollback(ctx)
	// The slow writer takes its revision first...
	if _, err := slow.Exec(ctx, `INSERT INTO ink_notebooks (id, title) VALUES ('aaaaaaaa-0000-4000-8000-000000000001', 'slow')`); err != nil {
		t.Fatal(err)
	}
	// ...a fast one takes a higher revision and commits.
	if _, err := pool.Exec(ctx, `INSERT INTO ink_notebooks (id, title) VALUES ('aaaaaaaa-0000-4000-8000-000000000002', 'fast')`); err != nil {
		t.Fatal(err)
	}
	done := make(chan PullResponse, 1)
	go func() {
		resp, err := svc.Pull(ctx, 0)
		if err != nil {
			t.Error(err)
		}
		done <- resp
	}()
	select {
	case resp := <-done:
		t.Fatalf("the pull answered while a write was in flight: %+v", resp)
	case <-time.After(300 * time.Millisecond):
	}
	if err := slow.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	resp := <-done
	if len(resp.Notebooks) != 2 {
		t.Fatalf("the pull must carry both writes, got %d (cursor %d)", len(resp.Notebooks), resp.Revision)
	}
	for _, n := range resp.Notebooks {
		if n.Revision > resp.Revision {
			t.Fatalf("a notebook above the cursor: %d > %d", n.Revision, resp.Revision)
		}
	}
}
