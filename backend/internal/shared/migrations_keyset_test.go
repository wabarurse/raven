package shared

import (
	"context"
	"testing"
	"time"
)

// E2E plan E3: migration 0020 adds the one-row keyset table and its down
// migration removes it again. updated_at is the trigger's, like every table.
func TestKeysetMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(20); err != nil {
		t.Fatalf("migrate to 0020: %v", err)
	}
	ctx := context.Background()
	if _, err := db.ExecContext(ctx, `INSERT INTO keyset (body, revision) VALUES ('{}', 1)`); err != nil {
		t.Fatalf("insert keyset: %v", err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO keyset (id, body, revision) VALUES (2, '{}', 1)`); err == nil {
		t.Error("a second keyset row must be refused")
	}
	if _, err := db.ExecContext(ctx, `UPDATE keyset SET revision = 0`); err == nil {
		t.Error("revision 0 must be refused (0 means no keyset)")
	}
	var created, updated time.Time
	if _, err := db.ExecContext(ctx, `UPDATE keyset SET updated_at = '2000-01-01', revision = 2`); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRowContext(ctx, `SELECT created_at, updated_at FROM keyset`).Scan(&created, &updated); err != nil {
		t.Fatal(err)
	}
	if updated.Year() == 2000 || updated.Before(created) {
		t.Errorf("updated_at must come from the trigger, got %v", updated)
	}
	// The down migration refuses while a keyset (or its history) exists.
	if _, err := db.ExecContext(ctx, `INSERT INTO keyset_history (revision, body) VALUES (2, '{}')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `DELETE FROM keyset_history`); err == nil {
		t.Error("keyset_history must be append-only")
	}
	if _, err := db.ExecContext(ctx, `UPDATE keyset_history SET body = 'x'`); err == nil {
		t.Error("keyset_history must not be rewritten")
	}
	if err := m.Steps(-1); err == nil {
		t.Fatal("down migration dropped an existing keyset")
	}
	if _, err := db.ExecContext(ctx, `SELECT body FROM keyset`); err != nil {
		t.Fatalf("keyset gone after a refused down: %v", err)
	}
	// Deliberate removal: empty both, clear the dirty flag, then down works.
	if _, err := db.ExecContext(ctx, `DELETE FROM keyset; TRUNCATE keyset_history`); err != nil {
		t.Fatal(err)
	}
	// The plan's recovery SQL (the image has no migrate tool). golang-migrate
	// records the TARGET of a down (19) as dirty before running it; the
	// refused down changed nothing, so put the version back to 20.
	var version int
	var dirty bool
	if err := db.QueryRowContext(ctx, `SELECT version, dirty FROM schema_migrations`).Scan(&version, &dirty); err != nil || !dirty || version != 19 {
		t.Fatalf("after the refused down: version=%d dirty=%v err=%v", version, dirty, err)
	}
	if _, err := db.ExecContext(ctx, `UPDATE schema_migrations SET version = 20, dirty = false`); err != nil {
		t.Fatal(err)
	}
	// With the flag cleared, migrating up (what the API does at boot) works again.
	if err := m.Up(); err != nil && err.Error() != "no change" {
		t.Fatalf("up after clearing the dirty flag: %v", err)
	}
	if err := m.Migrate(20); err != nil {
		t.Fatal(err)
	}
	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0020: %v", err)
	}
	if _, err := db.ExecContext(ctx, `SELECT 1 FROM keyset`); err == nil {
		t.Error("keyset must be dropped by the down migration")
	}
	if err := m.Migrate(20); err != nil {
		t.Fatalf("re-apply 0020: %v", err)
	}
}

// Migration 0021: staged blob uploads, at most one uncommitted stage per live
// object, reversible.
func TestBlobStagesMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(21); err != nil {
		t.Fatalf("migrate to 0021: %v", err)
	}
	ctx := context.Background()
	ins := `INSERT INTO blob_stages (id, target_key, state, size_bytes, sha256) VALUES (gen_random_uuid(), 'files/x/original.rvb', $1, 1, 'h')`
	if _, err := db.ExecContext(ctx, ins, "staged"); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, ins, "backed_up"); err == nil {
		t.Error("two open stages for one object must be refused")
	}
	for _, st := range []string{"committed", "finished", "aborted"} {
		if _, err := db.ExecContext(ctx, ins, st); err != nil {
			t.Errorf("closed stage %s refused: %v", st, err)
		}
	}
	if _, err := db.ExecContext(ctx, ins, "bogus"); err == nil {
		t.Error("unknown state accepted")
	}
	// Open stages (staged above) make the down migration refuse.
	if err := m.Steps(-1); err == nil {
		t.Fatal("down migration dropped open stages")
	}
	if _, err := db.ExecContext(ctx, `UPDATE blob_stages SET state = 'aborted' WHERE state NOT IN ('finished', 'aborted')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.ExecContext(ctx, `UPDATE schema_migrations SET version = 21, dirty = false`); err != nil {
		t.Fatal(err)
	}
	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0021: %v", err)
	}
	if _, err := db.ExecContext(ctx, `SELECT 1 FROM blob_stages`); err == nil {
		t.Error("blob_stages must be dropped by the down migration")
	}
	if err := m.Migrate(21); err != nil {
		t.Fatalf("re-apply 0021: %v", err)
	}
}
