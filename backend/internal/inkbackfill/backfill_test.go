package inkbackfill

import (
	"bytes"
	"context"
	"encoding/binary"
	"fmt"
	"hash/crc32"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/golang-migrate/migrate/v4"
	"github.com/golang-migrate/migrate/v4/database/postgres"
	"github.com/golang-migrate/migrate/v4/source/iofs"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/inknotes"
	"github.com/wabarurse/raven/internal/shared"

	"database/sql"

	_ "github.com/jackc/pgx/v5/stdlib"
)

// testdata/golden is a package written by the Swift converter (mobile/ink: GoodnotesImportTests.testTheGoldenPackageForTheServerBackfill keeps it current), so
// these tests read exactly what the real tool writes.
const golden = "testdata/golden"

type memStore struct {
	mu   sync.Mutex
	puts map[string][]byte
	n    int
}

func newMem() *memStore { return &memStore{puts: map[string][]byte{}} }
func (m *memStore) PutObject(_ context.Context, key string, data []byte, _ string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.puts[key] = append([]byte(nil), data...)
	m.n++
	return nil
}

func TestLoadsThePackageTheSwiftConverterWrote(t *testing.T) {
	pkgs, err := LoadDir(golden)
	if err != nil {
		t.Fatal(err)
	}
	if len(pkgs) != 1 {
		t.Fatalf("%d packages", len(pkgs))
	}
	p := pkgs[0]
	if p.Meta.Title != "Golden" || p.Meta.PageCount != 2 || p.Meta.CoverTone != "light" || p.Meta.NotebookID != "6c63ffac-2282-5c72-903b-0a3b71c5ac41" {
		t.Fatalf("meta %+v", p.Meta)
	}
	if len(p.Pages) != 2 || len(p.PageFiles) != 2 || len(p.Assets) != 1 {
		t.Fatalf("pages %d files %d assets %d", len(p.Pages), len(p.PageFiles), len(p.Assets))
	}
	// The fixture's page 1 holds a stroke and a line (2 strokes), page 2 one stroke.
	if p.Pages[0].Strokes != 2 || p.Pages[1].Strokes != 1 || p.Strokes() != 3 {
		t.Fatalf("strokes %d %d", p.Pages[0].Strokes, p.Pages[1].Strokes)
	}
	nb := p.Notebook()
	if nb.ManifestHash != p.Manifest.Hash || len(nb.Pages) != 2 || nb.Assets[0] != p.Assets[0].Hash || nb.HasCover {
		t.Fatalf("notebook %+v", nb)
	}
	if !p.EditedAt.Equal(time.Date(2023, 11, 14, 22, 15, 2, 0, time.UTC)) {
		t.Fatalf("editedAt %v", p.EditedAt)
	}
	// What the API would accept.
	if err := inknotes.Validate(&nb); err != nil {
		t.Fatal(err)
	}
}

func TestPlanNamesEveryObjectByTheInknotesBlobKeys(t *testing.T) {
	pkgs, _ := LoadDir(golden)
	blobs, err := blobsOf(pkgs[0])
	if err != nil {
		t.Fatal(err)
	}
	id := pkgs[0].Meta.NotebookID
	want := map[string]bool{
		"inknotes/" + id + "/manifests/" + pkgs[0].Manifest.Hash + ".rinkm":                                 true,
		"inknotes/" + id + "/assets/" + pkgs[0].Assets[0].Hash + ".img":                                     true,
		"inknotes/" + id + "/pages/" + pkgs[0].PageFiles[0].ID + "/" + pkgs[0].PageFiles[0].Hash + ".rinkp": true,
		"inknotes/" + id + "/pages/" + pkgs[0].PageFiles[1].ID + "/" + pkgs[0].PageFiles[1].Hash + ".rinkp": true,
	}
	if len(blobs) != len(want) {
		t.Fatalf("%d blobs", len(blobs))
	}
	for _, b := range blobs {
		if !want[b.Key] {
			t.Errorf("unexpected key %s", b.Key)
		}
	}
}

func TestDamagedPackagesAreRefused(t *testing.T) {
	copyTree := func(t *testing.T) string {
		dir := t.TempDir()
		for _, rel := range []string{"Golden.backfill.json", "Golden.inkbook/manifest.rinkm", "Golden.inkbook/pages", "Golden.inkbook/assets"} {
			src := filepath.Join(golden, rel)
			if info, _ := os.Stat(src); info.IsDir() {
				os.MkdirAll(filepath.Join(dir, rel), 0o755)
				entries, _ := os.ReadDir(src)
				for _, e := range entries {
					b, _ := os.ReadFile(filepath.Join(src, e.Name()))
					os.WriteFile(filepath.Join(dir, rel, e.Name()), b, 0o644)
				}
				continue
			}
			os.MkdirAll(filepath.Dir(filepath.Join(dir, rel)), 0o755)
			b, _ := os.ReadFile(src)
			os.WriteFile(filepath.Join(dir, rel), b, 0o644)
		}
		return dir
	}
	t.Run("flipped byte in a page file", func(t *testing.T) {
		dir := copyTree(t)
		files, _ := filepath.Glob(filepath.Join(dir, "Golden.inkbook/pages/*.rinkp"))
		b, _ := os.ReadFile(files[0])
		b[20] ^= 0xFF
		os.WriteFile(files[0], b, 0o644)
		if _, err := LoadDir(dir); err == nil || !strings.Contains(err.Error(), "checksum") {
			t.Fatalf("%v", err)
		}
	})
	t.Run("missing page file", func(t *testing.T) {
		dir := copyTree(t)
		files, _ := filepath.Glob(filepath.Join(dir, "Golden.inkbook/pages/*.rinkp"))
		os.Remove(files[0])
		if _, err := LoadDir(dir); err == nil || !strings.Contains(err.Error(), "no page file") {
			t.Fatalf("%v", err)
		}
	})
	t.Run("asset not named by its hash", func(t *testing.T) {
		dir := copyTree(t)
		files, _ := filepath.Glob(filepath.Join(dir, "Golden.inkbook/assets/*.img"))
		os.WriteFile(files[0], []byte("other"), 0o644)
		if _, err := LoadDir(dir); err == nil || !strings.Contains(err.Error(), "does not match its name") {
			t.Fatalf("%v", err)
		}
	})
	t.Run("sidecar page count differs from the manifest", func(t *testing.T) {
		dir := copyTree(t)
		p := filepath.Join(dir, "Golden.backfill.json")
		b, _ := os.ReadFile(p)
		os.WriteFile(p, bytes.Replace(b, []byte(`"pageCount" : 2`), []byte(`"pageCount" : 3`), 1), 0o644)
		if _, err := LoadDir(dir); err == nil || !strings.Contains(err.Error(), "3 pages") {
			t.Fatalf("%v", err)
		}
	})
	t.Run("no sidecar", func(t *testing.T) {
		if _, err := LoadDir(t.TempDir()); err == nil || !strings.Contains(err.Error(), "no *.backfill.json") {
			t.Fatalf("%v", err)
		}
	})
}

func TestManifestParserRejectsWhatItDoesNotKnow(t *testing.T) {
	manifest := func(version uint16, count uint32, body []byte) []byte {
		b := []byte("RINM")
		b = binary.LittleEndian.AppendUint16(b, version)
		b = binary.LittleEndian.AppendUint16(b, 0)
		b = binary.LittleEndian.AppendUint32(b, count)
		b = binary.LittleEndian.AppendUint64(b, 1)
		b = append(b, 4)
		b = append(b, []byte("dark")...)
		b = append(b, body...)
		return binary.LittleEndian.AppendUint32(b, crc32.ChecksumIEEE(b))
	}
	entry := func(strokes uint32) []byte {
		header := bytes.Repeat([]byte{0xAB}, 16)
		b := binary.LittleEndian.AppendUint32(nil, strokes)
		b = binary.LittleEndian.AppendUint32(b, 0)
		b = binary.LittleEndian.AppendUint32(b, uint32(len(header)))
		return append(b, header...)
	}
	if pages, err := ParseManifest(manifest(5, 1, entry(7))); err != nil || len(pages) != 1 || pages[0].Strokes != 7 || pages[0].ID != "abababab-abab-abab-abab-abababababab" {
		t.Fatalf("%+v %v", pages, err)
	}
	if _, err := ParseManifest(manifest(3, 0, nil)); err == nil {
		t.Error("version 3 is read")
	}
	if _, err := ParseManifest(manifest(6, 0, nil)); err == nil {
		t.Error("a newer version is read")
	}
	if _, err := ParseManifest(manifest(5, 2, entry(1))); err == nil {
		t.Error("a missing entry is read")
	}
	if _, err := ParseManifest(manifest(5, 0, entry(1))); err == nil {
		t.Error("stray bytes are read")
	}
	if _, err := ParseManifest([]byte("RINM")); err == nil {
		t.Error("a stub is read")
	}
}

func TestSameIsTheFingerprint(t *testing.T) {
	pkgs, _ := LoadDir(golden)
	a := pkgs[0].Notebook()
	b := pkgs[0].Notebook()
	if !Same(a, b) {
		t.Fatal("identical rows differ")
	}
	b.Pages = append([]inknotes.PageRef(nil), b.Pages...)
	b.Pages[1].Hash = strings.Repeat("0", 64)
	if Same(a, b) {
		t.Error("a page hash is not compared")
	}
	c := pkgs[0].Notebook()
	c.Title = "other"
	if Same(a, c) {
		t.Error("the title is not compared")
	}
	d := pkgs[0].Notebook()
	d.Assets = []string{strings.Repeat("1", 64)}
	if Same(a, d) {
		t.Error("an asset is not compared")
	}
}

func TestIsLocalEndpoint(t *testing.T) {
	for endpoint, want := range map[string]bool{
		"localhost:9000": true, "127.0.0.1:55001": true, "[::1]:9000": true, "http://localhost:9000": true, "localhost": true,
		"s3.example.com:9000": false, "https://minio.wq0x2e82a.com": false, "10.0.0.5:9000": false, "": false,
	} {
		if IsLocalEndpoint(endpoint) != want {
			t.Errorf("IsLocalEndpoint(%q) = %v", endpoint, !want)
		}
	}
}

func TestRedactAndIsLocal(t *testing.T) {
	if got := Redact("postgres://u:secret@db.example.com:5432/x"); strings.Contains(got, "secret") {
		t.Errorf("password shown: %s", got)
	}
	for url, want := range map[string]bool{
		"postgres://u:p@localhost:5432/x": true, "postgres://u:p@127.0.0.1:55432/x": true, "postgres://u:p@[::1]:5432/x": true,
		"postgres://u:p@db.example.com/x": false, "postgres://u:p@10.0.0.171/x": false, "not a url": false,
	} {
		if IsLocal(url) != want {
			t.Errorf("IsLocal(%q) = %v", url, !want)
		}
	}
}

// --- against a real PostgreSQL (TEST_DATABASE_URL: a superuser URL of a throwaway server, as the inknotes tests use) ---

func testDB(t *testing.T, migrateTo int) *pgxpool.Pool {
	t.Helper()
	base := os.Getenv("TEST_DATABASE_URL")
	if base == "" {
		t.Skip("TEST_DATABASE_URL is required for the PostgreSQL backfill checks")
	}
	ctx := context.Background()
	admin, err := pgxpool.New(ctx, base)
	if err != nil {
		t.Fatal(err)
	}
	name := fmt.Sprintf("twozero_backfill_test_%d", time.Now().UnixNano())
	if _, err = admin.Exec(ctx, "CREATE DATABASE "+name); err != nil {
		admin.Close()
		t.Fatal(err)
	}
	parsed, _ := url.Parse(base)
	parsed.Path = "/" + name
	t.Cleanup(func() {
		admin.Exec(ctx, "DROP DATABASE "+name+" WITH (FORCE)")
		admin.Close()
	})
	if migrateTo == 0 {
		err = shared.RunMigrations(parsed.String())
	} else {
		err = migrateUpTo(parsed.String(), uint(migrateTo))
	}
	if err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, parsed.String())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	return pool
}

func migrateUpTo(databaseURL string, version uint) error {
	src, err := iofs.New(os.DirFS("../shared"), "migrations")
	if err != nil {
		return err
	}
	db, err := sql.Open("pgx", databaseURL)
	if err != nil {
		return err
	}
	defer db.Close()
	driver, err := postgres.WithInstance(db, &postgres.Config{})
	if err != nil {
		return err
	}
	m, err := migrate.NewWithInstance("iofs", src, "postgres", driver)
	if err != nil {
		return err
	}
	return m.Migrate(version)
}

func count(t *testing.T, pool *pgxpool.Pool, q string) (n int) {
	t.Helper()
	if err := pool.QueryRow(context.Background(), q).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return
}

func TestRefusesADatabaseWithoutMigration0020(t *testing.T) {
	pool := testDB(t, 19)
	err := CheckSchema(context.Background(), pool)
	if err == nil || !strings.Contains(err.Error(), "0020") || !strings.Contains(err.Error(), "not applied") {
		t.Fatalf("%v", err)
	}
	full := testDB(t, 0)
	if err := CheckSchema(context.Background(), full); err != nil {
		t.Fatalf("a migrated database is refused: %v", err)
	}
	// A database that is not the API's at all.
	empty := testDB(t, 1)
	if _, err := empty.Exec(context.Background(), "DROP TABLE schema_migrations"); err != nil {
		t.Fatal(err)
	}
	if err := CheckSchema(context.Background(), empty); err == nil {
		t.Fatal("a database with no migrations table is accepted")
	}
}

func TestDryRunWritesNothingAndApplyIsIdempotent(t *testing.T) {
	ctx := context.Background()
	pool := testDB(t, 0)
	pkgs, err := LoadDir(golden)
	if err != nil {
		t.Fatal(err)
	}
	mem := newMem()
	b := &Backfiller{Svc: inknotes.NewService(inknotes.NewRepository(pool)), Store: mem}

	// Dry run: plan only. Nothing in the table, nothing stored.
	plans, err := b.Plan(ctx, pkgs)
	if err != nil {
		t.Fatal(err)
	}
	if plans[0].Action != Insert || len(plans[0].Blobs) != 4 {
		t.Fatalf("%+v", plans[0].Action)
	}
	var out bytes.Buffer
	WritePlan(&out, plans, false)
	WriteSummary(&out, plans, nil, false)
	for _, want := range []string{"would insert: 1 notebook row, 2 pages (2 with a file), 3 strokes, 1 assets, 4 objects", "DRY RUN: nothing was written", "page 1", "strokes 2"} {
		if !strings.Contains(out.String(), want) {
			t.Errorf("report lacks %q:\n%s", want, out.String())
		}
	}
	if n := count(t, pool, `SELECT count(*) FROM ink_notebooks`); n != 0 || mem.n != 0 {
		t.Fatalf("a dry run wrote: %d rows, %d objects", n, mem.n)
	}

	// Apply: the row and the four objects.
	results := b.Apply(ctx, plans)
	if results[0].Err != nil || results[0].Uploaded != 4 || results[0].Revision == 0 {
		t.Fatalf("%+v", results[0])
	}
	if count(t, pool, `SELECT count(*) FROM ink_notebooks`) != 1 || mem.n != 4 {
		t.Fatalf("rows/objects after apply: %d", mem.n)
	}
	for _, blob := range plans[0].Blobs {
		if _, ok := mem.puts[blob.Key]; !ok {
			t.Errorf("object %s not stored", blob.Key)
		}
	}
	// The row is what a device's pull gets: the same fingerprint, the delivery revision, no cover.
	pull, err := b.Svc.Pull(ctx, 0)
	if err != nil || len(pull.Notebooks) != 1 {
		t.Fatalf("%+v %v", pull, err)
	}
	got := pull.Notebooks[0]
	if !Same(got, pkgs[0].Notebook()) || got.ID != pkgs[0].Meta.NotebookID || got.Revision != results[0].Revision || got.HasCover || got.PageCount != 2 || got.Title != "Golden" || !got.EditedAt.Equal(pkgs[0].EditedAt) {
		t.Fatalf("row %+v", got)
	}

	// Run again: identical, nothing written, no new revision.
	plans2, _ := b.Plan(ctx, pkgs)
	if plans2[0].Action != SkipUnchanged || len(plans2[0].Blobs) != 0 {
		t.Fatalf("rerun action %s", plans2[0].Action)
	}
	before := mem.n
	results2 := b.Apply(ctx, plans2)
	pull2, _ := b.Svc.Pull(ctx, 0)
	if results2[0].Err != nil || mem.n != before || count(t, pool, `SELECT count(*) FROM ink_notebooks`) != 1 || pull2.Notebooks[0].Revision != got.Revision {
		t.Fatalf("a rerun changed something: %+v", results2[0])
	}

	// Never touches the other tables.
	for _, table := range []string{"notes", "hnotes", "hnote_pages", "files"} {
		var exists *string
		pool.QueryRow(ctx, `SELECT to_regclass('public.`+table+`')::text`).Scan(&exists)
		if exists != nil && count(t, pool, `SELECT count(*) FROM `+table) != 0 {
			t.Errorf("%s has rows", table)
		}
	}
}

func TestADifferentVersionIsLeftUnlessUpdateAndADeletedOneStaysDeleted(t *testing.T) {
	ctx := context.Background()
	pool := testDB(t, 0)
	pkgs, _ := LoadDir(golden)
	mem := newMem()
	svc := inknotes.NewService(inknotes.NewRepository(pool))
	b := &Backfiller{Svc: svc, Store: mem}
	plans, _ := b.Plan(ctx, pkgs)
	b.Apply(ctx, plans)
	first, _ := svc.Pull(ctx, 0)

	// A device edited the notebook meanwhile (a new manifest hash).
	edited := first.Notebooks[0]
	edited.ManifestHash = strings.Repeat("a", 64)
	edited.BaseRevision = edited.Revision
	edited.EditedAt = edited.EditedAt.Add(time.Hour)
	if r, err := svc.Push(ctx, inknotes.PushRequest{Notebooks: []inknotes.Notebook{edited}}); err != nil || r.Results[0].Status != inknotes.StatusApplied {
		t.Fatalf("%+v %v", r, err)
	}
	plans, _ = b.Plan(ctx, pkgs)
	if plans[0].Action != SkipDiffers || len(plans[0].Blobs) != 0 {
		t.Fatalf("action %s", plans[0].Action)
	}
	b.Apply(ctx, plans)
	cur, _ := svc.Pull(ctx, 0)
	if cur.Notebooks[0].ManifestHash != edited.ManifestHash {
		t.Fatal("a different version was overwritten without --update")
	}

	// --update alone does not lose the device's edit: the server's version is newer than the Goodnotes file.
	b.Update = true
	plans, _ = b.Plan(ctx, pkgs)
	if plans[0].Action != SkipEditedOnDevice || len(plans[0].Blobs) != 0 {
		t.Fatalf("action %s", plans[0].Action)
	}
	b.Apply(ctx, plans)
	if cur, _ = svc.Pull(ctx, 0); cur.Notebooks[0].ManifestHash != edited.ManifestHash {
		t.Fatal("--update overwrote a device's edit")
	}
	b.OverwriteDeviceEdits = true
	plans, _ = b.Plan(ctx, pkgs)
	if plans[0].Action != Update {
		t.Fatalf("action %s", plans[0].Action)
	}
	if res := b.Apply(ctx, plans); res[0].Err != nil {
		t.Fatal(res[0].Err)
	}
	cur, _ = svc.Pull(ctx, 0)
	if !Same(cur.Notebooks[0], pkgs[0].Notebook()) || cur.Notebooks[0].Revision <= first.Notebooks[0].Revision {
		t.Fatalf("update did not restore the package: %+v", cur.Notebooks[0])
	}

	// A device deletes it: a later run does not bring it back, even with --update.
	gone := cur.Notebooks[0]
	gone.Deleted = true
	gone.BaseRevision = gone.Revision
	if _, err := svc.Push(ctx, inknotes.PushRequest{Notebooks: []inknotes.Notebook{gone}}); err != nil {
		t.Fatal(err)
	}
	plans, _ = b.Plan(ctx, pkgs)
	if plans[0].Action != SkipDeleted {
		t.Fatalf("action %s", plans[0].Action)
	}
	b.Apply(ctx, plans)
	if n := count(t, pool, `SELECT count(*) FROM ink_notebooks WHERE deleted_at IS NULL`); n != 0 {
		t.Fatalf("a deleted notebook was brought back (%d live)", n)
	}
}

func TestUpdateReplacesAnOlderConversionThatNoDeviceEdited(t *testing.T) {
	ctx := context.Background()
	pool := testDB(t, 0)
	pkgs, _ := LoadDir(golden)
	svc := inknotes.NewService(inknotes.NewRepository(pool))
	b := &Backfiller{Svc: svc, Store: newMem()}
	plans, _ := b.Plan(ctx, pkgs)
	b.Apply(ctx, plans)
	first, _ := svc.Pull(ctx, 0)
	// The same document converted again differently (other options): the row differs but carries the Goodnotes file's own time, not a device's.
	older := first.Notebooks[0]
	older.ManifestHash = strings.Repeat("b", 64)
	older.BaseRevision = older.Revision
	if r, err := svc.Push(ctx, inknotes.PushRequest{Notebooks: []inknotes.Notebook{older}}); err != nil || r.Results[0].Status != inknotes.StatusApplied {
		t.Fatalf("%+v %v", r, err)
	}
	b.Update = true
	plans, _ = b.Plan(ctx, pkgs)
	if plans[0].Action != Update {
		t.Fatalf("action %s", plans[0].Action)
	}
	if res := b.Apply(ctx, plans); res[0].Err != nil {
		t.Fatal(res[0].Err)
	}
	if cur, _ := svc.Pull(ctx, 0); !Same(cur.Notebooks[0], pkgs[0].Notebook()) {
		t.Fatal("the older conversion was not replaced")
	}
}

func TestAFailedUploadLeavesNoRow(t *testing.T) {
	ctx := context.Background()
	pool := testDB(t, 0)
	pkgs, _ := LoadDir(golden)
	b := &Backfiller{Svc: inknotes.NewService(inknotes.NewRepository(pool)), Store: failingStore{}}
	plans, _ := b.Plan(ctx, pkgs)
	res := b.Apply(ctx, plans)
	if res[0].Err == nil || count(t, pool, `SELECT count(*) FROM ink_notebooks`) != 0 {
		t.Fatalf("a failed upload still wrote a row: %+v", res[0])
	}
}

type failingStore struct{}

func (failingStore) PutObject(context.Context, string, []byte, string) error {
	return fmt.Errorf("storage is down")
}

// A notebook the converter left records out of says so in the plan: the count is the sidecar's.
func TestRecordsLeftOutAtConversionAreReported(t *testing.T) {
	dir := t.TempDir()
	copyDir(t, golden, dir)
	side := `{"version":1,"source":"x.goodnotes","title":"Golden","entries":[{"label":"a","reason":"r","bytes":1,"tree":[],"recordsBase64":[]},{"label":"b","reason":"r","bytes":1,"tree":[],"recordsBase64":[]}]}`
	if err := os.WriteFile(filepath.Join(dir, "Golden.unknown-records.json"), []byte(side), 0o644); err != nil {
		t.Fatal(err)
	}
	pkgs, err := LoadDir(dir)
	if err != nil {
		t.Fatal(err)
	}
	if pkgs[0].LeftOut != 2 {
		t.Fatalf("left out %d", pkgs[0].LeftOut)
	}
	var out strings.Builder
	WritePlan(&out, []Plan{{Package: pkgs[0], Action: Insert}}, false)
	if !strings.Contains(out.String(), "LEFT OUT at conversion: 2 record(s)") {
		t.Fatal(out.String())
	}
	clean, _ := LoadDir(golden)
	if clean[0].LeftOut != 0 {
		t.Fatal("a package without a sidecar has records left out")
	}
}

func copyDir(t *testing.T, from, to string) {
	t.Helper()
	err := filepath.WalkDir(from, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, _ := filepath.Rel(from, path)
		if d.IsDir() {
			return os.MkdirAll(filepath.Join(to, rel), 0o755)
		}
		b, err := os.ReadFile(path)
		if err != nil {
			return err
		}
		return os.WriteFile(filepath.Join(to, rel), b, 0o644)
	})
	if err != nil {
		t.Fatal(err)
	}
}
