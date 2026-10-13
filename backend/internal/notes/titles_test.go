package notes_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/hnotes"
	"github.com/wabarurse/twozero2/internal/notes"
	"github.com/wabarurse/twozero2/internal/shared"
	notesync "github.com/wabarurse/twozero2/internal/sync"
)

// Each integration run owns a database, never the caller's existing data.
func titleTestPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_titles_%d", time.Now().UnixNano())
	if _, err = admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	t.Cleanup(func() { admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); admin.Close() })
	u, err := url.Parse(base)
	if err != nil {
		t.Fatal(err)
	}
	u.Path = "/" + name
	if err := shared.RunMigrations(u.String()); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, u.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func body(s string) map[string]json.RawMessage {
	var b map[string]json.RawMessage
	if err := json.Unmarshal([]byte(s), &b); err != nil {
		panic(err)
	}
	return b
}

func TestTitlesAcrossCRUDAndSync(t *testing.T) {
	pool := titleTestPool(t)
	ctx := context.Background()
	svc := notes.NewService(notes.NewRepository(pool))
	unnamed, err := svc.Create(ctx, body(`{"content":"# Body is not a title"}`))
	if err != nil || unnamed.Title != "new note (1)" {
		t.Fatalf("default: %+v / %v", unnamed, err)
	}
	second, err := svc.Create(ctx, body(`{"title":"  "}`))
	if err != nil || second.Title != "new note (2)" {
		t.Fatalf("second default: %+v / %v", second, err)
	}
	named, err := svc.Create(ctx, body(`{"title":"Atlas", "content":"Separate body"}`))
	if err != nil {
		t.Fatal(err)
	}
	edited, err := svc.Update(ctx, named.ID, body(`{"content":"Edited body"}`))
	if err != nil || edited.Title != "Atlas" {
		t.Fatalf("body changed title: %+v / %v", edited, err)
	}
	renamed, err := svc.Update(ctx, named.ID, body(`{"title":"Renamed"}`))
	if err != nil || renamed.Title != "Renamed" || renamed.Content != "Edited body" {
		t.Fatalf("rename: %+v / %v", renamed, err)
	}
	sync := notesync.NewService(pool, nil, "http://test")
	wireTitle := "From another device"
	wire := notesync.SyncNote{ID: named.ID, Title: &wireTitle, Content: "Synced body", CreatedAt: named.CreatedAt, UpdatedAt: time.Now().Add(time.Minute)}
	if _, err := sync.Push(ctx, notesync.PushRequest{Notes: []notesync.SyncNote{wire}}); err != nil {
		t.Fatal(err)
	}
	pulled, err := sync.Pull(ctx, time.Time{})
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, n := range pulled.Notes {
		if n.ID == named.ID {
			found = n.Title != nil && *n.Title == wireTitle && n.Content == wire.Content
		}
	}
	if !found {
		t.Fatalf("title missing from pull: %+v", pulled)
	}
	// Old clients omit title: newer body edits must retain the stored name.
	wire.Title = nil
	wire.UpdatedAt = wire.UpdatedAt.Add(time.Minute)
	if _, err := sync.Push(ctx, notesync.PushRequest{Notes: []notesync.SyncNote{wire}}); err != nil {
		t.Fatal(err)
	}
	got, err := svc.GetByID(ctx, named.ID)
	if err != nil || got.Title != wireTitle {
		t.Fatalf("legacy sync erased title: %+v / %v", got, err)
	}
	stale := "Stale title"
	wire.Title = &stale
	wire.UpdatedAt = named.UpdatedAt
	if _, err := sync.Push(ctx, notesync.PushRequest{Notes: []notesync.SyncNote{wire}}); err != nil {
		t.Fatal(err)
	}
	got, _ = svc.GetByID(ctx, named.ID)
	if got.Title != wireTitle {
		t.Fatal("stale title won LWW")
	}
	if _, err := svc.Delete(ctx, second.ID); err != nil {
		t.Fatal(err)
	}
	listed, err := svc.List(ctx)
	if err != nil || len(listed) != 2 {
		t.Fatalf("soft delete leaked: %+v / %v", listed, err)
	}

	hs := hnotes.NewService(hnotes.NewRepository(pool), nil, "http://test")
	h, err := hs.Create(ctx, body(`{}`))
	if err != nil || h.Title == nil || *h.Title != "new hnote (1)" {
		t.Fatalf("Hnote default: %+v / %v", h, err)
	}
	h, err = hs.Update(ctx, h.ID, body(`{"title":"Drawings"}`))
	if err != nil || h.Title == nil || *h.Title != "Drawings" {
		t.Fatalf("Hnote rename: %+v / %v", h, err)
	}
	hsync := hnotes.NewSyncService(pool, hs)
	req := hnotes.SyncPushRequest{Hnotes: []hnotes.SyncHnote{{ID: h.ID, Title: h.Title, CreatedAt: h.CreatedAt, UpdatedAt: h.UpdatedAt}}}
	if _, err := hsync.Push(ctx, req); err != nil {
		t.Fatal(err)
	}
	req.Hnotes[0].Title = nil
	if _, err := hsync.Push(ctx, req); err != nil {
		t.Fatal(err)
	}
	snapshot, err := hsync.Snapshot(ctx)
	if err != nil || len(snapshot.Hnotes) != 1 || *snapshot.Hnotes[0].Title != "Drawings" {
		t.Fatalf("Hnote sync: %+v / %v", snapshot, err)
	}
	h, err = hs.Update(ctx, h.ID, body(`{"title":null}`))
	if err != nil || h.Title == nil || !strings.HasPrefix(*h.Title, "new hnote (") {
		t.Fatalf("Hnote empty rename: %+v / %v", h, err)
	}
}

// Library metadata is editable on desktop while the iPad keeps uploading full
// drawing manifests. Neither stale true nor stale false may undo that choice.
func TestHnoteManifestPreservesExplicitBookmarks(t *testing.T) {
	pool := titleTestPool(t)
	ctx := context.Background()
	svc := hnotes.NewService(hnotes.NewRepository(pool), nil, "http://test")
	sync := hnotes.NewSyncService(pool, svc)
	note, err := svc.Create(ctx, body(`{"title":"Sketchbook"}`))
	if err != nil {
		t.Fatal(err)
	}
	for _, bookmarked := range []bool{true, false} {
		if _, err := svc.Update(ctx, note.ID, body(fmt.Sprintf(`{"is_pinned":%t}`, bookmarked))); err != nil {
			t.Fatal(err)
		}
		_, err := sync.Push(ctx, hnotes.SyncPushRequest{Hnotes: []hnotes.SyncHnote{{ID: note.ID, Title: note.Title, IsPinned: !bookmarked, CreatedAt: note.CreatedAt, UpdatedAt: note.UpdatedAt}}})
		if err != nil {
			t.Fatal(err)
		}
		current, err := svc.GetByID(ctx, note.ID)
		if err != nil || current.IsPinned != bookmarked {
			t.Fatalf("bookmark overwritten by stale manifest: %+v / %v", current, err)
		}
	}
}
