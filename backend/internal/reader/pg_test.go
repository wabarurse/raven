package reader

import (
	"context"
	"errors"
	"fmt"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"
)

// The library against a real PostgreSQL (TEST_DATABASE_URL: a superuser URL of a throwaway server; each test makes and drops its own database).
func testPool(t *testing.T) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for the PostgreSQL reader checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_reader_test_%d", time.Now().UnixNano())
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

func exec(t *testing.T, pool *pgxpool.Pool, sql string, args ...any) {
	t.Helper()
	if _, err := pool.Exec(context.Background(), sql, args...); err != nil {
		t.Fatalf("%s: %v", sql, err)
	}
}

// seed: notes and notebooks with known edit times (the newer the higher the number), and a deleted one of each kind.
func seed(t *testing.T, pool *pgxpool.Pool) {
	t.Helper()
	at := func(n int) time.Time { return time.Date(2027, 1, 1, 0, n, 0, 0, time.UTC) }
	for i, n := range []struct{ title, content string }{
		{"garden", "exact"}, {"Garden plan", "tomatoes"}, {"Gardening notes", "x"}, {"My garden shed", "x"},
		{"100% done", "x"}, {"a_b", "x"}, {`back\slash`, "x"}, {"Ünï Café", "x"},
	} {
		exec(t, pool, `INSERT INTO notes (id, title, content, updated_at) VALUES ($1, $2, $3, $4)`, fmt.Sprintf("00000000-0000-4000-8000-%012d", i+1), n.title, n.content, at(i))
	}
	exec(t, pool, `INSERT INTO notes (id, title, content, updated_at, deleted_at) VALUES ('00000000-0000-4000-8000-0000000000ff', 'Trashed garden', 'gone', $1, NOW())`, at(30))
	for i, n := range []string{"Garden sketches", "Sketchbook"} {
		exec(t, pool, `INSERT INTO ink_notebooks (id, title, page_count, pages, created_at, edited_at) VALUES ($1, $2, 2, $3::jsonb, $4, $4)`,
			fmt.Sprintf("11111111-0000-4000-8000-%012d", i+1), n, `[{"id":"aaaaaaaa-0000-4000-8000-000000000001","hash":"`+strings.Repeat("a", 64)+`"},{"id":"aaaaaaaa-0000-4000-8000-000000000002","hash":"`+strings.Repeat("b", 64)+`"}]`, at(10+i))
	}
	exec(t, pool, `INSERT INTO ink_notebooks (id, title, edited_at, created_at, deleted_at) VALUES ('11111111-0000-4000-8000-0000000000ff', 'Garden old', $1, $1, NOW())`, at(31))
}

func titles(entries []Entry) string {
	var out []string
	for _, e := range entries {
		out = append(out, string(e.Kind)+":"+e.Title)
	}
	return strings.Join(out, " | ")
}

func TestSearchAndRecentOnPostgres(t *testing.T) {
	pool := testPool(t)
	seed(t, pool)
	lib := NewPgLibrary(pool)
	ctx := context.Background()
	both := []Kind{KindNote, KindNotebook}
	cases := []struct {
		name, query string
		kinds       []Kind
		limit       int
		want        string
	}{
		{"whole title first, then starts-with, then contains, newest first in each", "garden", both, 10,
			"note:garden | notebook:Garden sketches | note:Gardening notes | note:Garden plan | note:My garden shed"},
		{"case does not matter", "GARDEN PL", both, 10, "note:Garden plan"},
		{"only notes", "garden", []Kind{KindNote}, 10, "note:garden | note:Gardening notes | note:Garden plan | note:My garden shed"},
		{"only notebooks", "sketch", []Kind{KindNotebook}, 10, "notebook:Sketchbook | notebook:Garden sketches"},
		{"the limit", "garden", both, 2, "note:garden | notebook:Garden sketches"},
		{"a deleted note and notebook never show", "trashed", both, 10, ""},
		{"a deleted notebook never shows", "old", both, 10, ""},
		{"a percent sign is a percent sign", "%", both, 10, "note:100% done"},
		{"an underscore is an underscore", "_", both, 10, "note:a_b"},
		{"a backslash is a backslash", `\`, both, 10, `note:back\slash`},
		{"a wildcard-only pattern matches nothing extra", "g%n", both, 10, ""},
		{"an injection attempt is just text", `' OR 1=1 --`, both, 10, ""},
		{"unicode folds case", "ÜNÏ", both, 10, "note:Ünï Café"},
		{"a 200 character query", strings.Repeat("g", 200), both, 10, ""},
	}
	for _, c := range cases {
		got, err := lib.Search(ctx, c.query, c.kinds, c.limit)
		if err != nil {
			t.Fatalf("%s: %v", c.name, err)
		}
		if titles(got) != c.want {
			t.Errorf("%s:\n got %s\nwant %s", c.name, titles(got), c.want)
		}
	}
	recent, err := lib.Recent(ctx, both, 4)
	if err != nil || titles(recent) != "notebook:Sketchbook | notebook:Garden sketches | note:Ünï Café | note:back\\slash" {
		t.Errorf("recent: %v %s", err, titles(recent))
	}
	if recent[0].Pages != 2 || recent[0].Edited.IsZero() {
		t.Errorf("a notebook entry carries its page count and edit time: %+v", recent[0])
	}
}

func TestReadingDeletedAndMissingItems(t *testing.T) {
	pool := testPool(t)
	seed(t, pool)
	lib := NewPgLibrary(pool)
	ctx := context.Background()
	if n, err := lib.Note(ctx, "00000000-0000-4000-8000-000000000002"); err != nil || n.Title != "Garden plan" || n.Content != "tomatoes" {
		t.Errorf("a live note: %+v %v", n, err)
	}
	for _, id := range []string{"00000000-0000-4000-8000-0000000000ff", "99999999-0000-4000-8000-000000000000"} {
		if _, err := lib.Note(ctx, id); !errors.Is(err, ErrNotFound) {
			t.Errorf("note %s: %v, want ErrNotFound", id, err)
		}
	}
	nb, err := lib.Notebook(ctx, "11111111-0000-4000-8000-000000000001")
	if err != nil || nb.Title != "Garden sketches" || len(nb.Pages) != 2 || nb.Pages[1].ID != "aaaaaaaa-0000-4000-8000-000000000002" {
		t.Errorf("a live notebook: %+v %v", nb, err)
	}
	for _, id := range []string{"11111111-0000-4000-8000-0000000000ff", "99999999-0000-4000-8000-000000000000"} {
		if _, err := lib.Notebook(ctx, id); !errors.Is(err, ErrNotFound) {
			t.Errorf("notebook %s: %v, want ErrNotFound", id, err)
		}
	}
}

// There is no write path: whatever a query says, PostgreSQL refuses a write made through the library's transaction.
func TestTheLibraryCannotWrite(t *testing.T) {
	pool := testPool(t)
	seed(t, pool)
	lib := NewPgLibrary(pool)
	ctx := context.Background()
	for _, sql := range []string{
		`UPDATE notes SET content = 'changed'`,
		`DELETE FROM notes`,
		`INSERT INTO notes (title, content) VALUES ('x', 'y')`,
		`UPDATE ink_notebooks SET title = 'changed'`,
		`DROP TABLE notes`,
	} {
		err := lib.read(ctx, func(tx pgx.Tx) error {
			_, err := tx.Exec(ctx, sql)
			return err
		})
		if err == nil || !strings.Contains(err.Error(), "read-only transaction") {
			t.Errorf("%s: %v, want a read-only transaction error", sql, err)
		}
	}
	var n int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM notes WHERE content = 'changed'`).Scan(&n); err != nil || n != 0 {
		t.Errorf("rows changed: %d %v", n, err)
	}
}
