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
// pulled in from Google and leaves everything created in TwoZero alone. An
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
		// Created in TwoZero, pushed to Google by a later worker cycle.
		`INSERT INTO events (name, start_date, created_at, google_event_id, google_updated_at, google_synced_at)
		 VALUES ('pushed event', NOW(), NOW() - INTERVAL '1 minute', 'g-event-pushed', NOW(), NOW())`,
		`INSERT INTO todos (name, created_at, google_task_id, google_updated_at, google_synced_at)
		 VALUES ('pushed todo', NOW() - INTERVAL '1 minute', 'g-task-pushed', NOW(), NOW())`,
		// Created in TwoZero, not synced yet.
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
					t.Errorf("%s %q created in TwoZero must be untouched, got %+v", table, name, row)
				}
			case strings.HasPrefix(name, "local"):
				if row.DeletedAt.Valid || row.GoogleID.Valid {
					t.Errorf("%s %q created in TwoZero must be untouched, got %+v", table, name, row)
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
	if err := m.Up(); err != nil {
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
	if err := m.Up(); err != nil {
		t.Fatal(err)
	}
}
