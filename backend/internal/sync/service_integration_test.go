package sync

import (
	"context"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"testing"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/twozero2/internal/shared"
)

func syncTestDatabase(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for isolated PostgreSQL sync checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_sync_test_%d", time.Now().UnixNano())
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
		_, err := admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)")
		if err != nil {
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

func TestRevisionCursorWaitsForCommitAndIncludesOldOfflineEdits(t *testing.T) {
	pool := syncTestDatabase(t)
	ctx := context.Background()
	svc := NewService(pool, nil, "http://test")
	first, err := svc.Pull(ctx, time.Time{}, 0)
	if err != nil {
		t.Fatal(err)
	}
	cursor, _ := strconv.ParseInt(first.Cursor, 10, 64)
	tx, err := pool.Begin(ctx)
	if err != nil {
		t.Fatal(err)
	}
	defer tx.Rollback(ctx)
	if _, err = tx.Exec(ctx, `INSERT INTO notes(title,content,updated_at) VALUES ('Offline','Written yesterday','2020-01-01')`); err != nil {
		t.Fatal(err)
	}
	type result struct {
		data PullResponse
		err  error
	}
	done := make(chan result, 1)
	go func() { data, err := svc.Pull(ctx, time.Time{}, cursor); done <- result{data, err} }()
	select {
	case <-done:
		t.Fatal("pull advanced before the pending write committed")
	case <-time.After(100 * time.Millisecond):
	}
	if err = tx.Commit(ctx); err != nil {
		t.Fatal(err)
	}
	select {
	case out := <-done:
		if out.err != nil {
			t.Fatal(out.err)
		}
		if len(out.data.Notes) != 1 || out.data.Notes[0].Content != "Written yesterday" {
			t.Fatalf("missed offline edit: %+v", out.data)
		}
		next, _ := strconv.ParseInt(out.data.Cursor, 10, 64)
		clean, err := svc.Pull(ctx, time.Time{}, next)
		if err != nil {
			t.Fatal(err)
		}
		if len(clean.Notes) != 0 {
			t.Fatal("unchanged note redelivered")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("pull did not finish after commit")
	}
}

func TestConcurrentPushPreservesDisplacedTextAndReturnsCanonicalRow(t *testing.T) {
	pool := syncTestDatabase(t)
	ctx := context.Background()
	svc := NewService(pool, nil, "http://test")
	title := "Concurrent"
	base := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	n := SyncNote{ID: "8a4ead30-46a2-4d3c-90e6-e0c292c5a376", Title: &title, Content: "Original", CreatedAt: base, UpdatedAt: base}
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}}); err != nil {
		t.Fatal(err)
	}
	n.BaseUpdatedAt = &base
	n.Content = "Phone text"
	n.UpdatedAt = base.Add(time.Second)
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}}); err != nil {
		t.Fatal(err)
	}
	n.Content = "Desktop text"
	n.UpdatedAt = base.Add(2 * time.Second)
	out, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}})
	if err != nil {
		t.Fatal(err)
	}
	if len(out.Notes) != 1 || out.Notes[0].Content != "Desktop text" {
		t.Fatalf("wrong canonical response: %+v", out)
	}
	var copies int
	if err := pool.QueryRow(ctx, `SELECT COUNT(*) FROM notes WHERE title LIKE '%conflict copy%' AND content = 'Phone text' AND deleted_at IS NULL`).Scan(&copies); err != nil {
		t.Fatal(err)
	}
	if copies != 1 {
		t.Fatalf("expected one conflict copy, got %d", copies)
	}
	// Retried and older writes neither duplicate copies nor replace newer content.
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}}); err != nil {
		t.Fatal(err)
	}
	n.Content = "Stale"
	n.UpdatedAt = base
	out, err = svc.Push(ctx, PushRequest{Notes: []SyncNote{n}})
	if err != nil {
		t.Fatal(err)
	}
	if out.Applied.Notes != 0 || out.Notes[0].Content != "Desktop text" {
		t.Fatalf("stale push did not reconcile: %+v", out)
	}
}
