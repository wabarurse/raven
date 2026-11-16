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
