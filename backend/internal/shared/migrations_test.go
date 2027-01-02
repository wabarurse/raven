package shared

import (
	"context"
	"database/sql"
	"fmt"
	"math/rand"
	"net/url"
	"os"
	"strings"
	"testing"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/postgres"
	"github.com/golang-migrate/migrate/v4/source/iofs"
)

// Migration tests need a real PostgreSQL. Set TEST_DATABASE_URL to a superuser
// connection (the docker-compose.dev.yml stack works:
// postgres://twozero:twozero@localhost:<port>/twozero?sslmode=disable); each
// test creates and drops its own throwaway database on that server, so the
// database named in the URL is never touched.
func testDatabase(t *testing.T) *sql.DB {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL not set; skipping PostgreSQL migration test")
	}
	admin, err := sql.Open("pgx", base)
	if err != nil {
		t.Fatalf("open admin connection: %v", err)
	}
	name := fmt.Sprintf("twozero_migration_test_%d", rand.Int63())
	if _, err := admin.Exec("CREATE DATABASE " + name); err != nil {
		admin.Close()
		t.Fatalf("create test database: %v", err)
	}
	parsed, err := url.Parse(base)
	if err != nil {
		t.Fatalf("parse TEST_DATABASE_URL: %v", err)
	}
	parsed.Path = "/" + name
	db, err := sql.Open("pgx", parsed.String())
	if err != nil {
		t.Fatalf("open test database: %v", err)
	}
	t.Cleanup(func() {
		db.Close()
		if _, err := admin.Exec("DROP DATABASE " + name + " WITH (FORCE)"); err != nil {
			t.Errorf("drop test database %s: %v", name, err)
		}
		admin.Close()
	})
	return db
}

func newMigrator(t *testing.T, db *sql.DB) *migrate.Migrate {
	t.Helper()
	src, err := iofs.New(migrationsFS, "migrations")
	if err != nil {
		t.Fatalf("open embedded migrations: %v", err)
	}
	driver, err := postgres.WithInstance(db, &postgres.Config{})
	if err != nil {
		t.Fatalf("migration driver: %v", err)
	}
	m, err := migrate.NewWithInstance("iofs", src, "postgres", driver)
	if err != nil {
		t.Fatalf("migrator: %v", err)
	}
	// Runs before testDatabase's cleanup (LIFO) so the driver's pinned
	// connection is released before the database is dropped.
	t.Cleanup(func() { m.Close() })
	return m
}

type googleRow struct {
	GoogleID  sql.NullString
	DeletedAt sql.NullString
}

func readGoogleRows(t *testing.T, db *sql.DB, table, idColumn string) map[string]googleRow {
	t.Helper()
	rows, err := db.Query(fmt.Sprintf("SELECT name, %s, deleted_at::text FROM %s", idColumn, table))
	if err != nil {
		t.Fatalf("read %s: %v", table, err)
	}
	defer rows.Close()
	out := map[string]googleRow{}
	for rows.Next() {
		var name string
		var row googleRow
		if err := rows.Scan(&name, &row.GoogleID, &row.DeletedAt); err != nil {
			t.Fatalf("scan %s: %v", table, err)
		}
		out[name] = row
	}
	return out
}

// WAB-188: migration 0012 deletes the events/todos that the WAB-177 merge
// pulled in from Google and leaves everything created in raven alone. An
// imported row is the only kind whose created_at equals its google_synced_at:
// ImportGoogleEvent/ImportGoogleTask stamp both in one INSERT, while a pushed
// row is created by the API and marked synced by a later worker cycle.
func TestPurgeGoogleImportsMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(11); err != nil {
		t.Fatalf("migrate to 0011: %v", err)
	}

	ctx := context.Background()
	seed := []string{
		// Pulled in from Google: created_at and google_synced_at share one NOW().
		`INSERT INTO events (name, start_date, google_event_id, google_updated_at, google_synced_at)
		 VALUES ('imported event', NOW(), 'g-event-imported', NOW() - INTERVAL '1 day', NOW())`,
		`INSERT INTO todos (name, google_task_id, google_updated_at, google_synced_at)
		 VALUES ('imported todo', 'g-task-imported', NOW() - INTERVAL '1 day', NOW())`,
		// Created in raven, pushed to Google by a later worker cycle.
		`INSERT INTO events (name, start_date, created_at, google_event_id, google_updated_at, google_synced_at)
		 VALUES ('pushed event', NOW(), NOW() - INTERVAL '1 minute', 'g-event-pushed', NOW(), NOW())`,
		`INSERT INTO todos (name, created_at, google_task_id, google_updated_at, google_synced_at)
		 VALUES ('pushed todo', NOW() - INTERVAL '1 minute', 'g-task-pushed', NOW(), NOW())`,
		// Created in raven, not synced yet.
		`INSERT INTO events (name, start_date) VALUES ('local event', NOW())`,
		`INSERT INTO todos (name) VALUES ('local todo')`,
		// Deleted by the user before the purge: the worker still owns that link.
		`INSERT INTO events (name, start_date, created_at, google_event_id, google_synced_at, deleted_at)
		 VALUES ('deleted event', NOW(), NOW() - INTERVAL '1 minute', 'g-event-deleted', NOW(), NOW())`,
		`INSERT INTO todos (name, created_at, google_task_id, google_synced_at, deleted_at)
		 VALUES ('deleted todo', NOW() - INTERVAL '1 minute', 'g-task-deleted', NOW(), NOW())`,
	}
	for _, statement := range seed {
		if _, err := db.ExecContext(ctx, statement); err != nil {
			t.Fatalf("seed %q: %v", strings.Fields(statement)[2], err)
		}
	}

	if err := m.Migrate(12); err != nil {
		t.Fatalf("migrate up: %v", err)
	}
	version, dirty, err := m.Version()
	if err != nil || dirty || version < 12 {
		t.Fatalf("expected clean schema version >= 12 after Up, got version=%d dirty=%v err=%v", version, dirty, err)
	}

	for table, idColumn := range map[string]string{"events": "google_event_id", "todos": "google_task_id"} {
		rows := readGoogleRows(t, db, table, idColumn)
		if len(rows) != 4 {
			t.Fatalf("%s: expected 4 rows, got %d", table, len(rows))
		}
		for name, row := range rows {
			switch {
			case strings.HasPrefix(name, "imported"):
				if !row.DeletedAt.Valid || row.GoogleID.Valid {
					t.Errorf("%s %q must be soft-deleted and unlinked from Google, got %+v", table, name, row)
				}
			case strings.HasPrefix(name, "pushed"):
				if row.DeletedAt.Valid || !row.GoogleID.Valid {
					t.Errorf("%s %q created in raven must be untouched, got %+v", table, name, row)
				}
			case strings.HasPrefix(name, "local"):
				if row.DeletedAt.Valid || row.GoogleID.Valid {
					t.Errorf("%s %q created in raven must be untouched, got %+v", table, name, row)
				}
			case strings.HasPrefix(name, "deleted"):
				if !row.DeletedAt.Valid || !row.GoogleID.Valid {
					t.Errorf("%s %q deleted before the purge must keep its Google link, got %+v", table, name, row)
				}
			default:
				t.Errorf("%s: unexpected row %q", table, name)
			}
		}
	}

	// The purge is not reversible, but the down file must still run.
	if err := m.Steps(-1); err != nil {
		t.Fatalf("migrate down one step: %v", err)
	}
	if version, _, _ := m.Version(); version != 11 {
		t.Fatalf("expected version 11 after stepping down, got %d", version)
	}
}

func TestNoteTitlesMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(12); err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		`INSERT INTO notes (content) VALUES ('# Keep body'), ('')`,
		`INSERT INTO hnotes (title) VALUES ('Named sketchbook'), (NULL), ('   '), ('new hnote (1)')`,
	} {
		if _, err := db.Exec(q); err != nil {
			t.Fatal(err)
		}
	}
	var before string
	if err := db.QueryRow(`SELECT updated_at::text FROM notes WHERE content = '# Keep body'`).Scan(&before); err != nil {
		t.Fatal(err)
	}
	// 0015 lifts first lines into titles; this test covers 0013 alone.
	if err := m.Migrate(14); err != nil {
		t.Fatal(err)
	}
	for _, table := range []string{"notes", "hnotes"} {
		var blank int
		if err := db.QueryRow("SELECT count(*) FROM " + table + " WHERE title IS NULL OR btrim(title) = ''").Scan(&blank); err != nil {
			t.Fatal(err)
		}
		if blank != 0 {
			t.Fatalf("%s still has %d unnamed rows", table, blank)
		}
		var title string
		if err := db.QueryRow("INSERT INTO " + table + " DEFAULT VALUES RETURNING title").Scan(&title); err != nil {
			t.Fatal(err)
		}
		if !strings.HasPrefix(title, "new ") {
			t.Fatalf("missing numbered default: %q", title)
		}
	}
	var body, title, updatedAt string
	if err := db.QueryRow(`SELECT content, title, updated_at::text FROM notes WHERE content = '# Keep body'`).Scan(&body, &title, &updatedAt); err != nil {
		t.Fatal(err)
	}
	if updatedAt != before {
		t.Fatal("metadata backfill must not overwrite the LWW edit clock")
	}
	if body != "# Keep body" || title == body {
		t.Fatalf("body/title coupled: %q / %q", body, title)
	}
	var count int
	if err := db.QueryRow(`SELECT count(*) FROM hnotes WHERE title = 'Named sketchbook'`).Scan(&count); err != nil || count != 1 {
		t.Fatalf("lost named Hnote: %d / %v", count, err)
	}
	if err := m.Steps(-1); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(14); err != nil {
		t.Fatal(err)
	}
}

// Migration 0015 lifts the pre-0013 convention (first text line = name) into
// the stored title for rows still carrying a numbered default.
func TestNoteTitlesFromContentMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(14); err != nil {
		t.Fatal(err)
	}
	seed := []struct{ id, title, content string }{
		{"00000000-0000-0000-0000-000000000001", "", "# serval\n\nLanguages: Python"},
		{"00000000-0000-0000-0000-000000000002", "", "[[note:00000000-0000-0000-0000-000000000001|# serval]]\n\n# polymarket email\n\nHey"},
		{"00000000-0000-0000-0000-000000000003", "", "testing this new doc"},
		{"00000000-0000-0000-0000-000000000004", "", "- user defined type\n    - variables"},
		{"00000000-0000-0000-0000-000000000005", "", "so we just implemented the files functionality (pdfs and images) in both the backend, desktop, and mobile."},
		{"00000000-0000-0000-0000-000000000006", "", "![img](http://x/1.png)\n\n"},
		{"00000000-0000-0000-0000-000000000007", "", ""},
		{"00000000-0000-0000-0000-000000000008", "Handwritten name", "# not the title"},
		{"00000000-0000-0000-0000-000000000009", "", "# serval"},
		{"00000000-0000-0000-0000-000000000010", "", "# meeting 12/03\r\nbody\r\n"},
	}
	for _, s := range seed {
		if _, err := db.Exec(`INSERT INTO notes (id, title, content) VALUES ($1, $2, $3)`, s.id, s.title, s.content); err != nil {
			t.Fatal(err)
		}
	}
	// Trashed rows are renamed too; the trash list shows titles.
	if _, err := db.Exec(`UPDATE notes SET deleted_at = NOW() WHERE id = $1`, seed[2].id); err != nil {
		t.Fatal(err)
	}
	type snap struct{ updatedAt, title string }
	before := map[string]snap{}
	for _, s := range seed {
		var v snap
		if err := db.QueryRow(`SELECT updated_at::text, title FROM notes WHERE id = $1`, s.id).Scan(&v.updatedAt, &v.title); err != nil {
			t.Fatal(err)
		}
		before[s.id] = v
	}
	var revisionBefore int64
	if err := db.QueryRow(`SELECT MAX(sync_revision) FROM notes`).Scan(&revisionBefore); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(15); err != nil {
		t.Fatal(err)
	}
	want := map[string][2]string{
		seed[0].id: {"serval", "Languages: Python"},
		seed[1].id: {"polymarket email", "[[note:00000000-0000-0000-0000-000000000001|# serval]]\n\nHey"},
		seed[2].id: {"testing this new doc", ""},
		seed[3].id: {"user defined type", "- user defined type\n    - variables"},
		seed[4].id: {"so we just implemented the files functionality (pdfs and", seed[4].content},
		seed[5].id: {before[seed[5].id].title, seed[5].content},
		seed[6].id: {before[seed[6].id].title, ""},
		seed[7].id: {"Handwritten name", "# not the title"},
		seed[8].id: {"serval (2)", ""},
		seed[9].id: {"meeting 12-03", "body\r\n"},
	}
	for id, w := range want {
		var title, content, updatedAt string
		var revision int64
		if err := db.QueryRow(`SELECT title, content, updated_at::text, sync_revision FROM notes WHERE id = $1`, id).Scan(&title, &content, &updatedAt, &revision); err != nil {
			t.Fatal(err)
		}
		if title != w[0] || content != w[1] {
			t.Errorf("%s: got %q / %q, want %q / %q", id, title, content, w[0], w[1])
		}
		if updatedAt != before[id].updatedAt {
			t.Errorf("%s: backfill must not overwrite the LWW edit clock", id)
		}
		if changed := title != before[id].title; changed != (revision > revisionBefore) {
			t.Errorf("%s: renamed=%v but sync_revision advanced=%v", id, changed, revision > revisionBefore)
		}
	}
	if err := m.Steps(-1); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(15); err != nil {
		t.Fatal(err)
	}
}

// WAB-217: migration 0016 lets several Linear accounts coexist (one row per
// workspace + Linear user) while the same account upserts instead of
// duplicating, and rolls back cleanly.
func TestLinearConnectionsMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(16); err != nil {
		t.Fatalf("migrate to 0016: %v", err)
	}
	ctx := context.Background()
	insert := `INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
	           VALUES ('linear', '{read}', $1, 'enc', $2, $3)`
	for _, row := range [][3]string{
		{"a@example.com", "wabarurse", "user-1"},
		{"b@example.com", "client-co", "user-2"},
		{"a@example.com", "client-co", "user-1"}, // same user, other workspace: distinct account
	} {
		if _, err := db.ExecContext(ctx, insert, row[0], row[1], row[2]); err != nil {
			t.Fatalf("insert %v: %v", row, err)
		}
	}
	if _, err := db.ExecContext(ctx, insert, "dup@example.com", "wabarurse", "user-1"); err == nil {
		t.Fatal("the same workspace + account must not insert twice")
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO connections (application, scopes) VALUES ('google', '{calendar}')`); err != nil {
		t.Fatalf("google rows are unaffected by the linear index: %v", err)
	}
	var count int
	if err := db.QueryRowContext(ctx, `SELECT count(*) FROM connections WHERE application = 'linear'`).Scan(&count); err != nil || count != 3 {
		t.Fatalf("linear rows = %d (%v), want 3", count, err)
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0016: %v", err)
	}
	if _, err := db.ExecContext(ctx, `SELECT workspace FROM connections`); err == nil {
		t.Fatal("workspace column must be gone after the down migration")
	}
	if err := m.Migrate(16); err != nil {
		t.Fatalf("re-apply 0016: %v", err)
	}
}

// WAB-234: migration 0017 removes todos, events and habits. Links pointing at
// them go with the tables, the CHECK constraints stop accepting those entity
// types, and the down file restores a usable schema.
func TestRemoveTodosEventsHabitsMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(16); err != nil {
		t.Fatalf("migrate to 0016: %v", err)
	}
	ctx := context.Background()

	var noteID, todoID string
	if err := db.QueryRowContext(ctx, `INSERT INTO notes (content) VALUES ('body') RETURNING id`).Scan(&noteID); err != nil {
		t.Fatalf("seed note: %v", err)
	}
	if err := db.QueryRowContext(ctx, `INSERT INTO todos (name) VALUES ('buy milk') RETURNING id`).Scan(&todoID); err != nil {
		t.Fatalf("seed todo: %v", err)
	}
	if _, err := db.ExecContext(ctx,
		`INSERT INTO links (entity_a_type, entity_a_id, entity_b_type, entity_b_id) VALUES ('note', $1, 'todo', $2)`,
		noteID, todoID); err != nil {
		t.Fatalf("seed link: %v", err)
	}
	// A link between surviving entity types must be left alone.
	var hnoteID string
	if err := db.QueryRowContext(ctx, `INSERT INTO hnotes DEFAULT VALUES RETURNING id`).Scan(&hnoteID); err != nil {
		t.Fatalf("seed hnote: %v", err)
	}
	if _, err := db.ExecContext(ctx,
		`INSERT INTO links (entity_a_type, entity_a_id, entity_b_type, entity_b_id) VALUES ('hnote', $1, 'note', $2)`,
		hnoteID, noteID); err != nil {
		t.Fatalf("seed surviving link: %v", err)
	}

	if err := m.Migrate(17); err != nil {
		t.Fatalf("migrate to 0017: %v", err)
	}

	for _, table := range []string{"todos", "events", "habits", "habit_entries"} {
		if _, err := db.ExecContext(ctx, "SELECT 1 FROM "+table); err == nil {
			t.Errorf("%s must be dropped", table)
		}
	}
	var links int
	if err := db.QueryRowContext(ctx, `SELECT count(*) FROM links`).Scan(&links); err != nil {
		t.Fatalf("count links: %v", err)
	}
	if links != 1 {
		t.Errorf("links = %d, want only the hnote↔note link", links)
	}
	if _, err := db.ExecContext(ctx,
		`INSERT INTO links (entity_a_type, entity_a_id, entity_b_type, entity_b_id) VALUES ('note', $1, 'todo', gen_random_uuid())`,
		noteID); err == nil {
		t.Error("a link to a todo must violate the narrowed CHECK constraint")
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0017: %v", err)
	}
	if _, err := db.ExecContext(ctx, `INSERT INTO todos (name) VALUES ('back again')`); err != nil {
		t.Fatalf("todos must exist again after the down migration: %v", err)
	}
	if err := m.Migrate(17); err != nil {
		t.Fatalf("re-apply 0017: %v", err)
	}
}

// Migration 0020: ravenink's notebooks get a table of their own (never hnotes'), the trigger stamps
// updated_at and a fresh sync_revision on every update, and the down file removes all of it.
func TestInkNotebooksMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(20); err != nil {
		t.Fatal(err)
	}
	var id string
	var rev1 int64
	if err := db.QueryRow(`INSERT INTO ink_notebooks (id, title) VALUES (gen_random_uuid(), 'a') RETURNING id, sync_revision`).Scan(&id, &rev1); err != nil {
		t.Fatal(err)
	}
	var before, after string
	var rev2 int64
	if err := db.QueryRow(`SELECT updated_at::text FROM ink_notebooks WHERE id = $1`, id).Scan(&before); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`SELECT pg_sleep(0.01)`); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`UPDATE ink_notebooks SET title = 'b', updated_at = '2000-01-01' WHERE id = $1 RETURNING updated_at::text, sync_revision`, id).Scan(&after, &rev2); err != nil {
		t.Fatal(err)
	}
	if after == before || strings.HasPrefix(after, "2000") {
		t.Fatalf("updated_at must be stamped by the trigger, got %s (was %s)", after, before)
	}
	if rev2 <= rev1 {
		t.Fatalf("sync_revision must grow on update: %d then %d", rev1, rev2)
	}
	if _, err := db.Exec(`INSERT INTO ink_notebooks (id, cover_tone) VALUES (gen_random_uuid(), 'blue')`); err == nil {
		t.Fatal("cover_tone must be dark or light")
	}
	if err := m.Steps(-1); err != nil {
		t.Fatalf("down: %v", err)
	}
	if _, err := db.Exec(`SELECT 1 FROM ink_notebooks`); err == nil {
		t.Fatal("the down file must drop ink_notebooks")
	}
	if err := m.Migrate(20); err != nil {
		t.Fatalf("up again: %v", err)
	}
}

// Migration 0021 removes the Google account connection: stored Google rows are
// deleted, Linear rows survive untouched and the Google-only unique index goes.
// The token columns stay (expand/contract): production moves blue/green, and
// the previous binary still names them in its connections queries, so its
// list and Linear upsert must keep working on the 0021 schema. The down file
// restores the index (not the rows).
func TestRemoveGoogleConnectionsMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(20); err != nil {
		t.Fatalf("migrate to 0020: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO connections (application, scopes, display_name, access_token, refresh_token, token_expires_at)
	                      VALUES ('google', '{calendar,tasks}', 'me@example.com', 'enc', 'enc', NOW())`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
	                      VALUES ('linear', '{read}', 'me@example.com', 'enc', 'wabarurse', 'user-1')`); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(21); err != nil {
		t.Fatalf("apply 0021: %v", err)
	}
	var google, linear int
	if err := db.QueryRow(`SELECT count(*) FILTER (WHERE application = 'google'), count(*) FILTER (WHERE application = 'linear') FROM connections`).Scan(&google, &linear); err != nil {
		t.Fatal(err)
	}
	if google != 0 || linear != 1 {
		t.Fatalf("after 0021: google rows = %d, linear rows = %d, want 0 and 1", google, linear)
	}
	var idx int
	if err := db.QueryRow(`SELECT count(*) FROM pg_indexes WHERE indexname = 'connections_google_unique_idx'`).Scan(&idx); err != nil || idx != 0 {
		t.Fatalf("google unique index count = %d (%v), want 0", idx, err)
	}
	var kept string
	if err := db.QueryRow(`SELECT access_token FROM connections WHERE application = 'linear'`).Scan(&kept); err != nil || kept != "enc" {
		t.Fatalf("linear key = %q (%v), want it untouched", kept, err)
	}

	// The previous binary's queries (connections/repository.go before 0021).
	const oldColumns = "id, application, scopes, display_name, access_token, refresh_token, token_expires_at, workspace, account_id, created_at, updated_at"
	if _, err := db.Exec(`SELECT ` + oldColumns + ` FROM connections ORDER BY created_at DESC`); err != nil {
		t.Fatalf("old binary's connections list must still run after 0021: %v", err)
	}
	if _, err := db.Exec(`
		INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
		VALUES ('linear', '{read}', 'me@example.com', 'enc2', 'wabarurse', 'user-1')
		ON CONFLICT (workspace, account_id) WHERE application = 'linear'
		DO UPDATE SET scopes = EXCLUDED.scopes, display_name = EXCLUDED.display_name, access_token = EXCLUDED.access_token
		RETURNING ` + oldColumns); err != nil {
		t.Fatalf("old binary's Linear upsert must still run after 0021: %v", err)
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0021: %v", err)
	}
	if err := db.QueryRow(`SELECT count(*) FROM pg_indexes WHERE indexname = 'connections_google_unique_idx'`).Scan(&idx); err != nil || idx != 1 {
		t.Fatalf("google unique index count = %d (%v), want 1 after down", idx, err)
	}
	if err := m.Migrate(21); err != nil {
		t.Fatalf("re-apply 0021: %v", err)
	}
}

// Migration 0022 removes the Linear connection: every stored connection row
// (the encrypted Linear API keys) is deleted. The table and its columns stay
// (expand/contract): the previous binary still lists, deletes and upserts in
// connections, so those queries must keep running on the 0022 schema. The down
// file is a no-op (deleted rows cannot come back); up/down/up must work.
func TestRemoveLinearConnectionsMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(21); err != nil {
		t.Fatalf("migrate to 0021: %v", err)
	}
	if _, err := db.Exec(`INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
	                      VALUES ('linear', '{read}', 'me@example.com', 'enc', 'wabarurse', 'user-1'),
	                             ('linear', '{read}', 'me@example.com', 'enc', 'client-co', 'user-1')`); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(22); err != nil {
		t.Fatalf("apply 0022: %v", err)
	}
	var rows int
	if err := db.QueryRow(`SELECT count(*) FROM connections`).Scan(&rows); err != nil || rows != 0 {
		t.Fatalf("connections rows after 0022 = %d (%v), want 0", rows, err)
	}

	// The previous binary's queries (connections/repository.go before 0022).
	const oldColumns = "id, application, scopes, display_name, access_token, refresh_token, token_expires_at, workspace, account_id, created_at, updated_at"
	if _, err := db.Exec(`SELECT ` + oldColumns + ` FROM connections ORDER BY created_at DESC`); err != nil {
		t.Fatalf("old binary's connections list must still run after 0022: %v", err)
	}
	upsert := `
		INSERT INTO connections (application, scopes, display_name, access_token, workspace, account_id)
		VALUES ('linear', '{read}', 'me@example.com', 'enc2', 'wabarurse', 'user-1')
		ON CONFLICT (workspace, account_id) WHERE application = 'linear'
		DO UPDATE SET scopes = EXCLUDED.scopes, display_name = EXCLUDED.display_name, access_token = EXCLUDED.access_token
		RETURNING ` + oldColumns
	if _, err := db.Exec(upsert); err != nil {
		t.Fatalf("old binary's Linear upsert must still run after 0022: %v", err)
	}
	var id string
	if err := db.QueryRow(`DELETE FROM connections WHERE application = 'linear' RETURNING id`).Scan(&id); err != nil {
		t.Fatalf("old binary's delete must still run after 0022: %v", err)
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("roll back 0022: %v", err)
	}
	if _, err := db.Exec(`SELECT ` + oldColumns + ` FROM connections`); err != nil {
		t.Fatalf("schema must be unchanged by the down file: %v", err)
	}
	if err := m.Migrate(22); err != nil {
		t.Fatalf("re-apply 0022: %v", err)
	}
}

// Migration 0023 (ravenink's folders) is expand-only: the previous binary's notebook statements (explicit column lists, no folder_id) keep
// running on the new schema, existing notebooks stay at the top of the library, folders share the notebooks' revision sequence and the
// triggers, the sibling-name index treats the root as one group, and the down file removes the table, the column and the indexes.
func TestInkFoldersMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(22); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO ink_notebooks (id, title) VALUES ('aaaaaaaa-0000-4000-8000-000000000001', 'before')`); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(23); err != nil {
		t.Fatalf("apply 0023: %v", err)
	}

	// The previous binary (inknotes/repository.go before 0023): its column list, its insert and its update.
	const oldColumns = "id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets, created_at, edited_at, sync_revision, deleted_at"
	if _, err := db.Exec(`SELECT ` + oldColumns + ` FROM ink_notebooks WHERE deleted_at IS NULL AND sync_revision > 0 ORDER BY sync_revision`); err != nil {
		t.Fatalf("old binary's pull must still run: %v", err)
	}
	var rev1, rev2 int64
	if err := db.QueryRow(`INSERT INTO ink_notebooks (id, title, bookmarked, page_count, cover_tone, has_cover, manifest_hash, pages, assets, created_at, edited_at, deleted_at)
		VALUES ('aaaaaaaa-0000-4000-8000-000000000002', 'old insert', false, 1, 'dark', false, '', '[]', '[]', NOW(), NOW(), NULL) RETURNING sync_revision`).Scan(&rev1); err != nil {
		t.Fatalf("old binary's insert must still run: %v", err)
	}
	if err := db.QueryRow(`UPDATE ink_notebooks SET title = 'old update', bookmarked = false, page_count = 1, cover_tone = 'dark', has_cover = false,
		manifest_hash = '', pages = '[]', assets = '[]', edited_at = NOW(), deleted_at = NULL WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001' RETURNING sync_revision`).Scan(&rev2); err != nil {
		t.Fatalf("old binary's update must still run: %v", err)
	}
	var folder sql.NullString
	if err := db.QueryRow(`SELECT folder_id FROM ink_notebooks WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'`).Scan(&folder); err != nil || folder.Valid {
		t.Fatalf("an existing notebook stays at the top: %v %v", folder, err)
	}

	// A folder takes its revision from the notebooks' sequence, and the update trigger stamps both columns.
	var f1, f2 int64
	var before, after string
	if err := db.QueryRow(`INSERT INTO ink_folders (id, name) VALUES ('bbbbbbbb-0000-4000-8000-000000000001', 'Math') RETURNING sync_revision, updated_at::text`).Scan(&f1, &before); err != nil {
		t.Fatal(err)
	}
	if f1 <= rev2 {
		t.Fatalf("folders and notebooks share one revision sequence: folder %d after notebook %d", f1, rev2)
	}
	if _, err := db.Exec(`SELECT pg_sleep(0.01)`); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`UPDATE ink_folders SET name = 'Maths', updated_at = '2000-01-01' WHERE id = 'bbbbbbbb-0000-4000-8000-000000000001' RETURNING sync_revision, updated_at::text`).Scan(&f2, &after); err != nil {
		t.Fatal(err)
	}
	if f2 <= f1 || after == before || strings.HasPrefix(after, "2000") {
		t.Fatalf("the triggers stamp revision and updated_at: %d→%d, %s→%s", f1, f2, before, after)
	}

	// Rules: root siblings share one name group; a tombstone frees the name; the foreign key holds; deleting a folder row by hand puts its notebooks at the top.
	if _, err := db.Exec(`INSERT INTO ink_folders (id, name) VALUES ('bbbbbbbb-0000-4000-8000-000000000002', 'MATHS')`); err == nil {
		t.Fatal("two live root folders with one name (case-insensitive) must violate the unique index")
	}
	if _, err := db.Exec(`UPDATE ink_folders SET deleted_at = NOW() WHERE id = 'bbbbbbbb-0000-4000-8000-000000000001'`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO ink_folders (id, name) VALUES ('bbbbbbbb-0000-4000-8000-000000000002', 'MATHS')`); err != nil {
		t.Fatalf("a deleted folder frees its name: %v", err)
	}
	if _, err := db.Exec(`UPDATE ink_notebooks SET folder_id = 'bbbbbbbb-0000-4000-8000-000000000009' WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'`); err == nil {
		t.Fatal("folder_id must reference a folder")
	}
	if _, err := db.Exec(`UPDATE ink_notebooks SET folder_id = 'bbbbbbbb-0000-4000-8000-000000000002' WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`DELETE FROM ink_folders WHERE id = 'bbbbbbbb-0000-4000-8000-000000000002'`); err != nil {
		t.Fatal(err)
	}
	if err := db.QueryRow(`SELECT folder_id FROM ink_notebooks WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'`).Scan(&folder); err != nil || folder.Valid {
		t.Fatalf("ON DELETE SET NULL: %v %v", folder, err)
	}

	for _, index := range []string{"ink_folders_sync_revision_idx", "ink_folders_sibling_name_uniq", "ink_notebooks_folder_idx"} {
		var def string
		if err := db.QueryRow(`SELECT indexdef FROM pg_indexes WHERE indexname = $1`, index).Scan(&def); err != nil {
			t.Fatalf("index %s: %v", index, err)
		}
		if index != "ink_folders_sync_revision_idx" && !strings.Contains(def, "WHERE") {
			t.Fatalf("index %s must be partial: %s", index, def)
		}
		if index == "ink_folders_sibling_name_uniq" && !strings.Contains(def, "NULLS NOT DISTINCT") {
			t.Fatalf("the sibling index must treat the root as one group: %s", def)
		}
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("down: %v", err)
	}
	if _, err := db.Exec(`SELECT 1 FROM ink_folders`); err == nil {
		t.Fatal("the down file must drop ink_folders")
	}
	if _, err := db.Exec(`SELECT folder_id FROM ink_notebooks`); err == nil {
		t.Fatal("the down file must drop ink_notebooks.folder_id")
	}
	var notebooks int
	if err := db.QueryRow(`SELECT count(*) FROM ink_notebooks`).Scan(&notebooks); err != nil || notebooks != 2 {
		t.Fatalf("the notebooks survive the down file: %d %v", notebooks, err)
	}
	if err := m.Migrate(23); err != nil {
		t.Fatalf("up again: %v", err)
	}
}

// Migration 0024 (title lookup for the read-only MCP server) is expand-only: two partial indexes and nothing else. The previous binary's
// note and notebook statements keep running, no row changes, the indexes serve "exact" and "starts with" lookups on live rows, and the down
// file drops them.
func TestTitleLookupIndexesMigration(t *testing.T) {
	db := testDatabase(t)
	m := newMigrator(t, db)
	if err := m.Migrate(23); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO notes (id, title, content) VALUES ('aaaaaaaa-0000-4000-8000-000000000001', 'Alpha', 'body')`); err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`INSERT INTO ink_notebooks (id, title) VALUES ('bbbbbbbb-0000-4000-8000-000000000001', 'Beta')`); err != nil {
		t.Fatal(err)
	}
	var notesBefore, booksBefore string
	if err := db.QueryRow(`SELECT (SELECT string_agg(n::text, ',') FROM notes n), (SELECT string_agg(b::text, ',') FROM ink_notebooks b)`).Scan(&notesBefore, &booksBefore); err != nil {
		t.Fatal(err)
	}
	if err := m.Migrate(24); err != nil {
		t.Fatalf("apply 0024: %v", err)
	}
	var notesAfter, booksAfter string
	if err := db.QueryRow(`SELECT (SELECT string_agg(n::text, ',') FROM notes n), (SELECT string_agg(b::text, ',') FROM ink_notebooks b)`).Scan(&notesAfter, &booksAfter); err != nil || notesAfter != notesBefore || booksAfter != booksBefore {
		t.Fatalf("0024 must not change a row: %v\n%s\n%s", err, notesAfter, booksAfter)
	}

	// The previous binary's statements (notes/repository.go, inknotes/repository.go, the title trigger) still run.
	for _, stmt := range []string{
		`INSERT INTO notes (title, content, is_pinned) VALUES ('', 'x', false)`,
		`UPDATE notes SET content = 'y' WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'`,
		`SELECT id, title, content, is_pinned, is_public, created_at, updated_at FROM notes WHERE deleted_at IS NULL ORDER BY is_pinned DESC, created_at DESC`,
		`UPDATE ink_notebooks SET title = 'Beta 2' WHERE id = 'bbbbbbbb-0000-4000-8000-000000000001'`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatalf("the previous binary's %q must still run: %v", stmt, err)
		}
	}

	// The indexes: live rows only, lower(title), usable for = and LIKE 'x%'.
	for _, index := range []string{"notes_title_lower_idx", "ink_notebooks_title_lower_idx"} {
		var def string
		if err := db.QueryRow(`SELECT indexdef FROM pg_indexes WHERE indexname = $1`, index).Scan(&def); err != nil {
			t.Fatalf("index %s: %v", index, err)
		}
		if !strings.Contains(def, "lower(title) text_pattern_ops") || !strings.Contains(def, "deleted_at IS NULL") {
			t.Fatalf("index %s = %s", index, def)
		}
	}
	// Enough rows that an index beats reading them all (the plan of two rows proves nothing).
	for _, stmt := range []string{
		`INSERT INTO notes (title, content) SELECT 'filler ' || g, '' FROM generate_series(1, 3000) g`,
		`INSERT INTO ink_notebooks (id, title) SELECT gen_random_uuid(), 'filler ' || g FROM generate_series(1, 3000) g`,
		`ANALYZE notes`, `ANALYZE ink_notebooks`,
	} {
		if _, err := db.Exec(stmt); err != nil {
			t.Fatal(err)
		}
	}
	conn, err := db.Conn(context.Background())
	if err != nil {
		t.Fatal(err)
	}
	defer conn.Close()
	if _, err := conn.ExecContext(context.Background(), `SET enable_seqscan = off`); err != nil {
		t.Fatal(err)
	}
	for _, q := range []string{
		`SELECT id FROM notes WHERE deleted_at IS NULL AND lower(title) = lower('alpha')`,
		`SELECT id FROM notes WHERE deleted_at IS NULL AND lower(title) LIKE lower('al') || '%'`,
		`SELECT id FROM ink_notebooks WHERE deleted_at IS NULL AND lower(title) LIKE lower('be') || '%'`,
	} {
		rows, err := conn.QueryContext(context.Background(), `EXPLAIN `+q)
		if err != nil {
			t.Fatal(err)
		}
		plan := ""
		for rows.Next() {
			var line string
			_ = rows.Scan(&line)
			plan += line + "\n"
		}
		rows.Close()
		if !strings.Contains(plan, "_title_lower_idx") {
			t.Errorf("%s does not use the index:\n%s", q, plan)
		}
	}

	if err := m.Steps(-1); err != nil {
		t.Fatalf("down: %v", err)
	}
	var left int
	if err := db.QueryRow(`SELECT count(*) FROM pg_indexes WHERE indexname IN ('notes_title_lower_idx', 'ink_notebooks_title_lower_idx')`).Scan(&left); err != nil || left != 0 {
		t.Fatalf("the down file must drop both indexes: %d %v", left, err)
	}
	var notes int
	if err := db.QueryRow(`SELECT count(*) FROM notes`).Scan(&notes); err != nil || notes != 3002 {
		t.Fatalf("the notes survive the down file: %d %v", notes, err)
	}
	if err := m.Migrate(24); err != nil {
		t.Fatalf("up again: %v", err)
	}
}
