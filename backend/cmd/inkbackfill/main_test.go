package main

import (
	"bytes"
	"context"
	"fmt"
	"net/url"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/postgres"
	"github.com/golang-migrate/migrate/v4/source/iofs"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/shared"

	"database/sql"

	_ "github.com/jackc/pgx/v5/stdlib"
)

const golden = "../../internal/inkbackfill/testdata/golden"

func envOf(m map[string]string) func(string) string { return func(k string) string { return m[k] } }

func exec(args []string, env map[string]string) (code int, out, errOut string) {
	var o, e bytes.Buffer
	code = run(args, &o, &e, envOf(env))
	return code, o.String(), e.String()
}

func TestUsageAndConfigErrors(t *testing.T) {
	if code, _, e := exec(nil, nil); code != 2 || !strings.Contains(e, "--from") {
		t.Errorf("no --from: %d %s", code, e)
	}
	if code, _, e := exec([]string{"--from", golden}, map[string]string{"DATABASE_URL": "postgres://x"}); code != 2 || !strings.Contains(e, "S3_ENDPOINT") {
		t.Errorf("missing env: %d %s", code, e)
	}
	full := map[string]string{"DATABASE_URL": "postgres://u:secret@db.example.com:5432/x", "S3_ENDPOINT": "http://s3", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}
	code, out, e := exec([]string{"--from", golden}, full)
	if code != 2 || !strings.Contains(e, "not on this machine") || strings.Contains(e, "secret") || out != "" {
		t.Errorf("a remote database is not refused without --allow-remote: %d %q %q", code, out, e)
	}
	remoteStore := map[string]string{"DATABASE_URL": "postgres://u:p@localhost/x", "S3_ENDPOINT": "s3.example.com:9000", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}
	if code, out, e := exec([]string{"--from", golden}, remoteStore); code != 2 || !strings.Contains(e, "storage s3.example.com:9000 is not on this machine") || out != "" {
		t.Errorf("a remote object store is not refused without --allow-remote: %d %q %q", code, out, e)
	}
	localBoth := map[string]string{"DATABASE_URL": "postgres://u:p@localhost/x", "S3_ENDPOINT": "localhost:9000", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}
	if code, _, e := exec([]string{"--from", golden, "--overwrite-device-edits"}, localBoth); code != 2 || !strings.Contains(e, "only goes with --update") {
		t.Errorf("--overwrite-device-edits without --update: %d %s", code, e)
	}
	if code, _, e := exec([]string{"--from", t.TempDir()}, map[string]string{"DATABASE_URL": "postgres://u:p@localhost/x", "S3_ENDPOINT": "e", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}); code != 1 || !strings.Contains(e, "no *.backfill.json") {
		t.Errorf("empty directory: %d %s", code, e)
	}
}

func database(t *testing.T, upTo uint) string {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for the PostgreSQL command checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_backfillcmd_test_%d", time.Now().UnixNano())
	if _, err := admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)"); admin.Close() })
	u, _ := url.Parse(base)
	u.Path = "/" + name
	if upTo == 0 {
		if err := shared.RunMigrations(u.String()); err != nil {
			t.Fatal(err)
		}
		return u.String()
	}
	src, _ := iofs.New(os.DirFS("../../internal/shared"), "migrations")
	db, _ := sql.Open("pgx", u.String())
	defer db.Close()
	driver, _ := postgres.WithInstance(db, &postgres.Config{})
	m, _ := migrate.NewWithInstance("iofs", src, "postgres", driver)
	if err := m.Migrate(upTo); err != nil {
		t.Fatal(err)
	}
	return u.String()
}

func TestRefusesAnUnmigratedDatabaseAndNeverWritesInADryRun(t *testing.T) {
	old := map[string]string{"DATABASE_URL": database(t, 19), "S3_ENDPOINT": "http://127.0.0.1:1", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}
	code, _, e := exec([]string{"--from", golden, "--apply"}, old)
	if code != 1 || !strings.Contains(e, "0020") || !strings.Contains(e, "never migrates") {
		t.Fatalf("an unmigrated database: %d %s", code, e)
	}

	// A dry run needs the database (read-only) and no storage at all: the endpoint above does not exist.
	dbURL := database(t, 0)
	env := map[string]string{"DATABASE_URL": dbURL, "S3_ENDPOINT": "http://127.0.0.1:1", "S3_ACCESS_KEY": "a", "S3_SECRET_KEY": "b", "S3_BUCKET": "c"}
	code, out, e := exec([]string{"--from", golden}, env)
	if code != 0 || !strings.Contains(out, "DRY RUN") || !strings.Contains(out, "would insert") || !strings.Contains(out, "nothing was written") {
		t.Fatalf("dry run: %d\n%s\n%s", code, out, e)
	}
	pool, _ := pgxpool.New(context.Background(), dbURL)
	defer pool.Close()
	var n int
	pool.QueryRow(context.Background(), `SELECT count(*) FROM ink_notebooks`).Scan(&n)
	if n != 0 {
		t.Fatalf("a dry run wrote %d rows", n)
	}
	if strings.Contains(out, "xxxxx") == false && strings.Contains(out, "twozero:twozero") {
		t.Errorf("the password is printed: %s", out)
	}
}

// With a real object store (TEST_S3_ENDPOINT, TEST_S3_ACCESS_KEY, TEST_S3_SECRET_KEY: the dev stack's MinIO): --apply twice.
func TestApplyTwiceAgainstARealObjectStore(t *testing.T) {
	endpoint := os.Getenv("TEST_S3_ENDPOINT")
	if endpoint == "" {
		t.Skip("TEST_S3_ENDPOINT (and TEST_S3_ACCESS_KEY, TEST_S3_SECRET_KEY) are required for the object store check")
	}
	dbURL := database(t, 0)
	env := map[string]string{"DATABASE_URL": dbURL, "S3_ENDPOINT": endpoint, "S3_ACCESS_KEY": os.Getenv("TEST_S3_ACCESS_KEY"), "S3_SECRET_KEY": os.Getenv("TEST_S3_SECRET_KEY"), "S3_BUCKET": fmt.Sprintf("backfilltest%d", time.Now().UnixNano())}
	code, out, e := exec([]string{"--from", golden, "--apply"}, env)
	if code != 0 || !strings.Contains(out, "stored") || !strings.Contains(out, "4 objects uploaded") {
		t.Fatalf("apply: %d\n%s\n%s", code, out, e)
	}
	code, out, e = exec([]string{"--from", golden, "--apply"}, env)
	if code != 0 || !strings.Contains(out, "skip (already there, identical)") || strings.Contains(out, "stored") {
		t.Fatalf("rerun: %d\n%s\n%s", code, out, e)
	}
	pool, _ := pgxpool.New(context.Background(), dbURL)
	defer pool.Close()
	var n int
	pool.QueryRow(context.Background(), `SELECT count(*) FROM ink_notebooks`).Scan(&n)
	if n != 1 {
		t.Fatalf("%d rows after two applies", n)
	}
}
