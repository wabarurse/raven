package hnotes

import (
	"context"
	"encoding/json"
	"fmt"
	"net/url"
	"os"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// The notebook layout is creation-only. These tests pin that down at every
// seam the server exposes: the manifest decoder, the PATCH allow-list, and
// (against a real PostgreSQL, when TEST_DATABASE_URL is set) the sync upsert
// and the snapshot the device hydrates from.

func TestNormalizeLayoutDefaultsToPages(t *testing.T) {
	for in, want := range map[string]string{"": LayoutPages, "pages": LayoutPages, "infinite": LayoutInfinite, "spiral": LayoutPages, "Infinite": LayoutPages} {
		if got := NormalizeLayout(in); got != want {
			t.Errorf("NormalizeLayout(%q) = %q, want %q", in, got, want)
		}
	}
}

func TestSyncManifestWithoutLayoutDecodesAsPages(t *testing.T) {
	// A pre-layout client omits the field entirely.
	var req SyncPushRequest
	if err := json.Unmarshal([]byte(`{"hnotes":[{"id":"h1","title":"old","isPinned":false,"hasPreview":false,"createdAt":"2026-01-01T00:00:00Z","updatedAt":"2026-01-01T00:00:00Z"}]}`), &req); err != nil {
		t.Fatal(err)
	}
	if got := NormalizeLayout(req.Hnotes[0].Layout); got != LayoutPages {
		t.Fatalf("omitted layout → %q, want pages", got)
	}
	var withLayout SyncPushRequest
	if err := json.Unmarshal([]byte(`{"hnotes":[{"id":"h2","layout":"infinite"}]}`), &withLayout); err != nil {
		t.Fatal(err)
	}
	if withLayout.Hnotes[0].Layout != LayoutInfinite {
		t.Fatalf("layout not decoded: %+v", withLayout.Hnotes[0])
	}
}

func TestPatchAllowListExcludesLayout(t *testing.T) {
	if _, ok := patchAllowList["layout"]; ok {
		t.Fatal("layout must not be patchable — it is fixed at creation")
	}
}

// ── PostgreSQL ────────────────────────────────────────────────────────────

func hnoteTestDatabase(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for isolated PostgreSQL hnote sync checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_hnote_test_%d", time.Now().UnixNano())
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

func layoutOf(t *testing.T, svc Service, id string) string {
	t.Helper()
	h, err := svc.GetByID(context.Background(), id)
	if err != nil {
		t.Fatal(err)
	}
	return h.Layout
}

func TestSyncPushInsertsLayoutButNeverChangesIt(t *testing.T) {
	pool := hnoteTestDatabase(t)
	ctx := context.Background()
	svc := NewService(NewRepository(pool), nil, "http://test")
	sync := NewSyncService(pool, svc)
	now := time.Now().UTC().Truncate(time.Second)
	title := "Endless"
	infinite := SyncHnote{ID: "00000000-0000-4000-8000-000000000001", Title: &title, Layout: LayoutInfinite, CreatedAt: now, UpdatedAt: now}
	legacy := SyncHnote{ID: "00000000-0000-4000-8000-000000000002", Title: &title, CreatedAt: now, UpdatedAt: now} // no layout: an older client

	if _, err := sync.Push(ctx, SyncPushRequest{ClientTime: now, Hnotes: []SyncHnote{infinite, legacy}}); err != nil {
		t.Fatal(err)
	}
	if got := layoutOf(t, svc, infinite.ID); got != LayoutInfinite {
		t.Fatalf("first push: layout %q, want infinite", got)
	}
	if got := layoutOf(t, svc, legacy.ID); got != LayoutPages {
		t.Fatalf("legacy push: layout %q, want pages", got)
	}

	// A later manifest that claims the other layout (a tampered or buggy
	// client) changes the title but leaves the layout alone, both ways.
	renamed := "Still endless"
	flipped := infinite
	flipped.Title = &renamed
	flipped.Layout = LayoutPages
	flippedLegacy := legacy
	flippedLegacy.Layout = LayoutInfinite
	if _, err := sync.Push(ctx, SyncPushRequest{ClientTime: now, Hnotes: []SyncHnote{flipped, flippedLegacy}}); err != nil {
		t.Fatal(err)
	}
	got, err := svc.GetByID(ctx, infinite.ID)
	if err != nil {
		t.Fatal(err)
	}
	if got.Layout != LayoutInfinite || got.Title == nil || *got.Title != renamed {
		t.Fatalf("re-push flipped layout or lost title: %+v", got)
	}
	if got := layoutOf(t, svc, legacy.ID); got != LayoutPages {
		t.Fatalf("re-push flipped the legacy notebook to %q", got)
	}

	// The snapshot the device hydrates from carries the layout.
	snap, err := sync.Snapshot(ctx)
	if err != nil {
		t.Fatal(err)
	}
	layouts := map[string]string{}
	for _, h := range snap.Hnotes {
		layouts[h.ID] = h.Layout
	}
	if layouts[infinite.ID] != LayoutInfinite || layouts[legacy.ID] != LayoutPages {
		t.Fatalf("snapshot layouts: %v", layouts)
	}
	body, _ := json.Marshal(snap.Hnotes[0])
	var decoded map[string]any
	_ = json.Unmarshal(body, &decoded)
	if _, ok := decoded["layout"]; !ok {
		t.Fatalf("snapshot JSON lacks layout: %s", body)
	}
}

func TestCreateHonoursLayoutAndPatchIgnoresIt(t *testing.T) {
	pool := hnoteTestDatabase(t)
	ctx := context.Background()
	svc := NewService(NewRepository(pool), nil, "http://test")

	created, err := svc.Create(ctx, map[string]json.RawMessage{"layout": json.RawMessage(`"infinite"`)})
	if err != nil {
		t.Fatal(err)
	}
	if created.Layout != LayoutInfinite {
		t.Fatalf("create: layout %q", created.Layout)
	}
	defaulted, err := svc.Create(ctx, map[string]json.RawMessage{"title": json.RawMessage(`"plain"`)})
	if err != nil {
		t.Fatal(err)
	}
	if defaulted.Layout != LayoutPages {
		t.Fatalf("create without layout: %q", defaulted.Layout)
	}

	// PATCH with a layout and nothing else is "no fields"; with a title it
	// applies the title only.
	if _, err := svc.Update(ctx, created.ID, map[string]json.RawMessage{"layout": json.RawMessage(`"pages"`)}); err == nil {
		t.Fatal("PATCH {layout} must be rejected as having no updatable fields")
	}
	updated, err := svc.Update(ctx, created.ID, map[string]json.RawMessage{"layout": json.RawMessage(`"pages"`), "title": json.RawMessage(`"renamed"`)})
	if err != nil {
		t.Fatal(err)
	}
	if updated.Layout != LayoutInfinite || updated.Title == nil || *updated.Title != "renamed" {
		t.Fatalf("PATCH changed layout: %+v", updated)
	}

	// The column itself refuses anything else.
	if _, err := pool.Exec(ctx, `UPDATE hnotes SET layout = 'spiral' WHERE id = $1`, created.ID); err == nil {
		t.Fatal("CHECK constraint should reject an unknown layout")
	}
}
