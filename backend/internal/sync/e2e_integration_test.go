package sync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/shared"
)

// E3 of the E2E plan (.claude/plans/2026-11-15-e2e-encryption.md): the sync
// routes with a keyset. These need TEST_DATABASE_URL like the other sync
// integration tests.

type memStorage struct {
	puts map[string][]byte
}

func (m *memStorage) ObjectETag(_ context.Context, key string) (string, bool, error) {
	if _, ok := m.puts[key]; !ok {
		return "", false, nil
	}
	return `"etag"`, true, nil
}

func (m *memStorage) PutObject(_ context.Context, key string, data []byte, _ string) error {
	if m.puts == nil {
		m.puts = map[string][]byte{}
	}
	m.puts[key] = append([]byte(nil), data...)
	return nil
}

// router is the production wiring of the sync routes, optionally without the
// keyset gate (the pre-E3 server) for the S0 comparison.
func router(pool *pgxpool.Pool, store Storage, withGate bool) http.Handler {
	r := chi.NewRouter()
	r.Route("/api", func(api chi.Router) {
		if withGate {
			api.Use(keyset.Gate(keyset.NewStore(pool).Info))
		}
		NewHandler(NewService(pool, store, "http://test"), store).RegisterRoutes(api)
	})
	return r
}

func send(h http.Handler, method, path string, body any, headers map[string]string) *httptest.ResponseRecorder {
	var buf bytes.Buffer
	switch b := body.(type) {
	case nil:
	case []byte:
		buf.Write(b)
	default:
		_ = json.NewEncoder(&buf).Encode(b)
	}
	req := httptest.NewRequest(method, path, &buf)
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

// normalize drops what legitimately differs between two runs: server clocks
// and the id/clock/title-suffix of a server-made conflict copy.
func normalize(t *testing.T, raw []byte) string {
	t.Helper()
	var v any
	if err := json.Unmarshal(raw, &v); err != nil {
		t.Fatalf("not JSON: %s", raw)
	}
	var walk func(any) any
	walk = func(x any) any {
		switch m := x.(type) {
		case map[string]any:
			delete(m, "serverTime")
			if title, ok := m["title"].(string); ok && strings.Contains(title, "(conflict copy ") {
				m["title"] = title[:strings.Index(title, "(conflict copy ")] + "(conflict copy …)"
				m["id"], m["createdAt"], m["updatedAt"] = "copy", "copy", "copy"
			}
			for k, val := range m {
				m[k] = walk(val)
			}
		case []any:
			for i := range m {
				m[i] = walk(m[i])
			}
		}
		return x
	}
	out, _ := json.Marshal(walk(v))
	return string(out)
}

const noteID = "8a4ead30-46a2-4d3c-90e6-e0c292c5a376"
const fileID = "0b6c1f9e-2f7e-4c55-9f1f-0a1b2c3d4e5f"

// s0Script is what today's clients do: create, pull, edit, a concurrent edit
// that makes a server conflict copy, a file with its blob, and a cursor pull.
// No request carries X-Raven-Crypto.
func s0Script(t *testing.T, h http.Handler) []string {
	base := time.Date(2026, 11, 1, 10, 0, 0, 0, time.UTC)
	title := "Plan"
	n := SyncNote{ID: noteID, Title: &title, Content: "first", CreatedAt: base, UpdatedAt: base}
	steps := []struct {
		method, path string
		body         any
	}{
		{"POST", "/api/sync/push", PushRequest{Notes: []SyncNote{n}}},
		{"GET", "/api/sync/pull?cursor=0", nil},
	}
	edit := n
	edit.BaseUpdatedAt = &base
	edit.Content = "phone"
	edit.UpdatedAt = base.Add(time.Second)
	concurrent := edit
	concurrent.Content = "desktop"
	concurrent.UpdatedAt = base.Add(2 * time.Second)
	file := SyncFilePush{ID: fileID, Name: "scan.txt", Ext: "txt", MimeType: "text/plain", SizeBytes: 5, CreatedAt: base, UpdatedAt: base}
	steps = append(steps, []struct {
		method, path string
		body         any
	}{
		{"POST", "/api/sync/push", PushRequest{Notes: []SyncNote{edit}}},
		{"POST", "/api/sync/push", PushRequest{Notes: []SyncNote{concurrent}}},
		{"PUT", "/api/sync/files/" + fileID + "/blob?ext=txt&mime=text/plain", []byte("hello")},
		{"POST", "/api/sync/push", PushRequest{Files: []SyncFilePush{file}}},
		{"GET", "/api/sync/pull?cursor=0", nil},
		{"GET", "/api/sync/pull?since=" + base.Format(time.RFC3339Nano), nil},
		{"POST", "/api/sync/push", []byte("{bad json")},
	}...)
	out := []string{}
	for _, s := range steps {
		rec := send(h, s.method, s.path, s.body, nil)
		out = append(out, strconv.Itoa(rec.Code)+" "+normalize(t, rec.Body.Bytes()))
	}
	return out
}

// Plan E3 acceptance: in S0 the server answers exactly as before E3. The same
// old-client script runs against the pre-E3 wiring (no gate) and the E3
// wiring with no keyset and with a "plaintext" keyset; every response matches.
func TestS0ResponsesIdenticalToPreE3(t *testing.T) {
	want := s0Script(t, router(syncTestDatabase(t), &memStorage{}, false))
	if !strings.Contains(strings.Join(want, "\n"), "(conflict copy …)") {
		t.Fatalf("script must exercise the server conflict copy: %v", want)
	}
	noKeyset := s0Script(t, router(syncTestDatabase(t), &memStorage{}, true))
	pool := syncTestDatabase(t)
	keysettest.Seed(t, pool, keysettest.Document(keyset.StatePlaintext, 1))
	plaintextKeyset := s0Script(t, router(pool, &memStorage{}, true))
	for i := range want {
		if noKeyset[i] != want[i] {
			t.Errorf("step %d, no keyset:\n got %s\nwant %s", i, noKeyset[i], want[i])
		}
		if plaintextKeyset[i] != want[i] {
			t.Errorf("step %d, plaintext keyset:\n got %s\nwant %s", i, plaintextKeyset[i], want[i])
		}
	}
}

func countNotes(t *testing.T, pool *pgxpool.Pool) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(context.Background(), `SELECT COUNT(*) FROM notes WHERE deleted_at IS NULL`).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// The S3 path (service.go conflict copy) must never build a copy out of
// ciphertext. A stale-base push that involves an envelope is not applied and
// the canonical (server) row comes back for the client to decrypt and copy.
func TestStaleBaseEnvelopePushIsNotAppliedAndMakesNoCopy(t *testing.T) {
	for _, state := range []string{"", keyset.StatePlaintext, keyset.StateMigrating, keyset.StateEncrypted} {
		t.Run("state="+state, func(t *testing.T) {
			pool := syncTestDatabase(t)
			if state != "" {
				keysettest.Seed(t, pool, keysettest.Document(state, 1))
			}
			ctx := context.Background()
			svc := NewService(pool, nil, "http://test")
			base := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
			title := keysettest.Envelope(1, 8)
			n := SyncNote{ID: noteID, Title: &title, Content: keysettest.Envelope(1, 40), CreatedAt: base, UpdatedAt: base}
			if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}}); err != nil {
				t.Fatal(err)
			}
			// Phone edits on top of base: applies (matching base).
			phone := n
			phone.BaseUpdatedAt = &base
			phone.Content = keysettest.Envelope(1, 41)
			phone.UpdatedAt = base.Add(time.Second)
			out, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{phone}})
			if err != nil || out.Applied.Notes != 1 {
				t.Fatalf("matching-base push: %+v %v", out, err)
			}
			// Desktop edits the same base later in time: today this would copy
			// the phone's ciphertext into "(conflict copy …)" and overwrite it.
			desk := phone
			desk.Content = keysettest.Envelope(1, 42)
			desk.UpdatedAt = base.Add(2 * time.Second)
			out, err = svc.Push(ctx, PushRequest{Notes: []SyncNote{desk}})
			if err != nil {
				t.Fatal(err)
			}
			if out.Applied.Notes != 0 || len(out.Notes) != 1 || out.Notes[0].Content != phone.Content || !out.Notes[0].UpdatedAt.Equal(phone.UpdatedAt) {
				t.Fatalf("stale envelope push must return the server row untouched: %+v", out)
			}
			if c := countNotes(t, pool); c != 1 {
				t.Fatalf("a conflict copy was made out of ciphertext: %d notes", c)
			}
			var copies int
			_ = pool.QueryRow(ctx, `SELECT COUNT(*) FROM notes WHERE title LIKE '%conflict copy%'`).Scan(&copies)
			if copies != 0 {
				t.Fatal("conflict copy row exists")
			}
			// Mixed: plaintext server row (pre-migration) vs envelope push, and
			// the reverse, are both refused too — neither side can be compared.
			if state != keyset.StateEncrypted {
				plainID := "1f2e3d4c-5b6a-4987-8a7b-6c5d4e3f2a1b"
				pt := "plain"
				p := SyncNote{ID: plainID, Title: &pt, Content: "plain body", CreatedAt: base, UpdatedAt: base.Add(time.Second)}
				if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{p}}); err != nil {
					t.Fatal(err)
				}
				enc := p
				enc.BaseUpdatedAt = &base // stale
				et := keysettest.Envelope(1, 5)
				enc.Title = &et
				enc.Content = keysettest.Envelope(1, 9)
				enc.UpdatedAt = base.Add(3 * time.Second)
				out, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{enc}})
				if err != nil || out.Applied.Notes != 0 || out.Notes[0].Content != "plain body" {
					t.Fatalf("mixed stale push: %+v %v", out, err)
				}
				if c := countNotes(t, pool); c != 2 {
					t.Fatalf("mixed stale push made a copy: %d notes", c)
				}
			}
			// A fresh base (the client rebased on the canonical row) applies.
			rebased := desk
			rebased.BaseUpdatedAt = &phone.UpdatedAt
			out, err = svc.Push(ctx, PushRequest{Notes: []SyncNote{rebased}})
			if err != nil || out.Applied.Notes != 1 || out.Notes[0].Content != desk.Content {
				t.Fatalf("rebased push: %+v %v", out, err)
			}
		})
	}
}

func seedNote(t *testing.T, svc Service, id, title, content string, at time.Time, deleted bool) {
	t.Helper()
	n := SyncNote{ID: id, Title: &title, Content: content, IsPinned: true, IsPublic: true, IsDeleted: deleted, CreatedAt: at, UpdatedAt: at}
	if _, err := svc.Push(context.Background(), PushRequest{Notes: []SyncNote{n}}); err != nil {
		t.Fatal(err)
	}
}

type noteRow struct {
	title, content     string
	updated            time.Time
	revision           int64
	pinned, public, td bool
}

func readNote(t *testing.T, pool *pgxpool.Pool, id string) noteRow {
	t.Helper()
	var r noteRow
	var deleted *time.Time
	if err := pool.QueryRow(context.Background(), `SELECT title, content, updated_at, sync_revision, is_pinned, is_public, deleted_at FROM notes WHERE id = $1`, id).Scan(&r.title, &r.content, &r.updated, &r.revision, &r.pinned, &r.public, &deleted); err != nil {
		t.Fatal(err)
	}
	r.td = deleted != nil
	return r
}

// The X-Raven-Reencrypt compare-and-swap (plan §3.2, E3 acceptance):
// equal ts + plaintext → replace; equal ts + same kid → no-op; newer kid →
// replace; different ts → no-op. updated_at never moves, flags never change,
// sync_revision is bumped so other devices pull.
func TestReencryptCompareAndSwap(t *testing.T) {
	pool := syncTestDatabase(t)
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 2, keysettest.Key{Kid: 1}, keysettest.Key{Kid: 2}))
	h := router(pool, &memStorage{}, true)
	svc := NewService(pool, nil, "http://test")
	at := time.Date(2026, 10, 1, 8, 30, 0, 123456000, time.UTC) // µs precision, like a REST-made row
	seedNote(t, svc, noteID, "Plain title", "plain body", at, true)
	before := readNote(t, pool, noteID)

	push := func(title, content string, ts time.Time) (PushResponse, int) {
		n := SyncNote{ID: noteID, Title: &title, Content: content, CreatedAt: at, UpdatedAt: ts}
		rec := send(h, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{n}}, map[string]string{keyset.CryptoHeader: "1", keyset.ReencryptHeader: "1"})
		var env struct {
			Data PushResponse `json:"data"`
		}
		_ = json.Unmarshal(rec.Body.Bytes(), &env)
		return env.Data, rec.Code
	}

	// Different updated_at (someone really edited meanwhile) → no-op.
	if out, code := push(keysettest.Envelope(1, 4), keysettest.Envelope(1, 9), at.Add(time.Second)); code != 200 || out.Applied.Notes != 0 {
		t.Fatalf("different ts: %d %+v", code, out)
	}
	if got := readNote(t, pool, noteID); got.content != "plain body" || got.revision != before.revision {
		t.Fatalf("different ts changed the row: %+v", got)
	}

	// Equal updated_at (a JS client echoing it at ms precision) + plaintext → replace.
	t1, c1 := keysettest.Envelope(1, 4), keysettest.Envelope(1, 9)
	out, code := push(t1, c1, at.Truncate(time.Millisecond))
	if code != 200 || out.Applied.Notes != 1 || len(out.Notes) != 1 || out.Notes[0].Content != c1 {
		t.Fatalf("plaintext → kid 1: %d %+v", code, out)
	}
	got := readNote(t, pool, noteID)
	if got.title != t1 || got.content != c1 || !got.updated.Equal(before.updated) || got.revision <= before.revision {
		t.Fatalf("replace must keep updated_at and bump sync_revision: before %+v after %+v", before, got)
	}
	if !got.pinned || !got.public || !got.td {
		t.Fatalf("re-encrypt changed flags or trash state: %+v", got)
	}
	// Other devices see it on their next cursor pull.
	pulled, err := svc.Pull(context.Background(), time.Time{}, before.revision)
	if err != nil || len(pulled.Notes) != 1 || pulled.Notes[0].Content != c1 {
		t.Fatalf("cursor pull after re-encrypt: %+v %v", pulled, err)
	}

	// Equal ts + same kid → no-op (a retry, or a second migrator).
	if out, _ := push(keysettest.Envelope(1, 4), keysettest.Envelope(1, 9), at); out.Applied.Notes != 0 || out.Notes[0].Content != c1 {
		t.Fatalf("same kid: %+v", out)
	}
	// Equal ts + newer kid (re-key) → replace.
	t2, c2 := keysettest.Envelope(2, 4), keysettest.Envelope(2, 9)
	if out, _ := push(t2, c2, at); out.Applied.Notes != 1 || out.Notes[0].Content != c2 {
		t.Fatalf("newer kid: %+v", out)
	}
	// Older kid never goes back.
	if out, _ := push(keysettest.Envelope(1, 4), keysettest.Envelope(1, 9), at); out.Applied.Notes != 0 || out.Notes[0].Content != c2 {
		t.Fatalf("older kid: %+v", out)
	}
	final := readNote(t, pool, noteID)
	if !final.updated.Equal(before.updated) {
		t.Fatalf("updated_at moved: %v → %v", before.updated, final.updated)
	}

	// A re-encrypt push must carry envelopes and a title; rows the server
	// doesn't have are skipped, never created.
	if _, code := push("plain", keysettest.Envelope(2, 9), at); code != http.StatusUnprocessableEntity {
		t.Fatalf("plaintext in a re-encrypt push: %d", code)
	}
	rec := send(h, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{{ID: noteID, Content: keysettest.Envelope(2, 9), UpdatedAt: at}}}, map[string]string{keyset.CryptoHeader: "1", keyset.ReencryptHeader: "1"})
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("re-encrypt without title: %d", rec.Code)
	}
	ghostTitle := keysettest.Envelope(2, 4)
	ghost := SyncNote{ID: "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee", Title: &ghostTitle, Content: keysettest.Envelope(2, 4), CreatedAt: at, UpdatedAt: at}
	rec = send(h, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{ghost}}, map[string]string{keyset.CryptoHeader: "1", keyset.ReencryptHeader: "1"})
	if rec.Code != 200 {
		t.Fatalf("ghost: %d %s", rec.Code, rec.Body.String())
	}
	var exists bool
	_ = pool.QueryRow(context.Background(), `SELECT EXISTS (SELECT 1 FROM notes WHERE id = $1)`, ghost.ID).Scan(&exists)
	if exists {
		t.Fatal("re-encrypt created a row")
	}
}

func TestReencryptFilesMovesToTheEncryptedObject(t *testing.T) {
	pool := syncTestDatabase(t)
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	svc := NewService(pool, nil, "http://test")
	ctx := context.Background()
	at := time.Date(2026, 10, 1, 8, 30, 0, 0, time.UTC)
	f := SyncFilePush{ID: fileID, Name: "report.pdf", Ext: "pdf", MimeType: "application/pdf", SizeBytes: 100, HasThumbnail: true, IsPinned: true, CreatedAt: at, UpdatedAt: at}
	if _, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{f}}); err != nil {
		t.Fatal(err)
	}
	enc := f
	enc.Name = keysettest.Envelope(1, 30)
	enc.Ext, enc.MimeType, enc.HasThumbnail, enc.SizeBytes = "rvb", "application/octet-stream", false, 152
	stale := enc
	stale.UpdatedAt = at.Add(time.Minute)
	if out, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{stale}}, PushOptions{Reencrypt: true}); err != nil || out.Applied.Files != 0 {
		t.Fatalf("different ts: %+v %v", out, err)
	}
	out, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{enc}}, PushOptions{Reencrypt: true})
	if err != nil || out.Applied.Files != 1 {
		t.Fatalf("re-encrypt file: %+v %v", out, err)
	}
	var name, key, mime string
	var thumb *string
	var updated time.Time
	var pinned bool
	if err := pool.QueryRow(ctx, `SELECT name, storage_key, mime_type, thumbnail_key, updated_at, is_pinned FROM files WHERE id = $1`, fileID).Scan(&name, &key, &mime, &thumb, &updated, &pinned); err != nil {
		t.Fatal(err)
	}
	if name != enc.Name || key != "files/"+fileID+"/original.rvb" || mime != "application/octet-stream" || thumb != nil || !updated.Equal(at) || !pinned {
		t.Fatalf("file row after re-encrypt: %s %s %s %v %v %v", name, key, mime, thumb, updated, pinned)
	}
	if out, _ := svc.Push(ctx, PushRequest{Files: []SyncFilePush{enc}}, PushOptions{Reencrypt: true}); out.Applied.Files != 0 {
		t.Fatal("same-kid retry re-applied")
	}
}

func appStatus(err error) int {
	var appErr *shared.AppError
	if errors.As(err, &appErr) {
		return appErr.Status
	}
	return 0
}

// Strict mode (state "encrypted"): only envelopes under a listed, non-retired
// kid get in; one bad field refuses the whole batch before anything is written.
func TestStrictModeRejectsPlaintextPushes(t *testing.T) {
	pool := syncTestDatabase(t)
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateEncrypted, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}))
	svc := NewService(pool, nil, "http://test")
	ctx := context.Background()
	at := time.Now().UTC().Truncate(time.Millisecond)
	good := keysettest.Envelope(2, 10)
	okNote := SyncNote{ID: noteID, Title: &good, Content: keysettest.Envelope(2, 20), CreatedAt: at, UpdatedAt: at}

	plain := "Plain"
	retired := keysettest.Envelope(1, 10)
	unknown := keysettest.Envelope(9, 10)
	cases := map[string]PushRequest{
		"plain title":   {Notes: []SyncNote{okNote, {ID: "11111111-1111-4111-8111-111111111111", Title: &plain, Content: good, CreatedAt: at, UpdatedAt: at}}},
		"plain content": {Notes: []SyncNote{{ID: noteID, Title: &good, Content: "body", CreatedAt: at, UpdatedAt: at}}},
		"empty content": {Notes: []SyncNote{{ID: noteID, Title: &good, Content: "", CreatedAt: at, UpdatedAt: at}}},
		"retired kid":   {Notes: []SyncNote{{ID: noteID, Title: &retired, Content: good, CreatedAt: at, UpdatedAt: at}}},
		"unknown kid":   {Notes: []SyncNote{{ID: noteID, Title: &unknown, Content: good, CreatedAt: at, UpdatedAt: at}}},
		"plain file":    {Notes: []SyncNote{okNote}, Files: []SyncFilePush{{ID: fileID, Name: "scan.pdf", Ext: "pdf", CreatedAt: at, UpdatedAt: at}}},
	}
	for name, req := range cases {
		if _, err := svc.Push(ctx, req); appStatus(err) != http.StatusUnprocessableEntity {
			t.Errorf("%s: err=%v", name, err)
		}
	}
	if c := countNotes(t, pool); c != 0 {
		t.Fatalf("a refused batch wrote %d notes", c)
	}
	// Valid envelopes, and an older client's nil title, go through.
	okFile := SyncFilePush{ID: fileID, Name: keysettest.Envelope(2, 30), Ext: "rvb", CreatedAt: at, UpdatedAt: at}
	if out, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{okNote}, Files: []SyncFilePush{okFile}}); err != nil || out.Applied.Notes != 1 || out.Applied.Files != 1 {
		t.Fatalf("valid push: %+v %v", out, err)
	}
	noTitle := okNote
	noTitle.Title = nil
	noTitle.Content = keysettest.Envelope(2, 21)
	noTitle.BaseUpdatedAt = &at
	noTitle.UpdatedAt = at.Add(time.Second)
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{noTitle}}); err != nil {
		t.Fatalf("nil title: %v", err)
	}

	// Migrating: plaintext still allowed (rows are mixed until the migrator ends).
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}))
	if _, err := svc.Push(ctx, cases["plain title"]); err != nil {
		t.Fatalf("migrating refused plaintext: %v", err)
	}
}

// File blob uploads: no server PDF rendering once the account has left
// plaintext or for RVB1 bytes; strict mode refuses non-RVB1 bytes.
func TestFileBlobUploadNeverRendersCiphertext(t *testing.T) {
	calls := 0
	orig := generateThumbnail
	generateThumbnail = func(context.Context, []byte) ([]byte, error) { calls++; return []byte("png"), nil }
	t.Cleanup(func() { generateThumbnail = orig })

	put := func(info keyset.Info, body []byte) (*httptest.ResponseRecorder, *memStorage) {
		store := &memStorage{}
		h := NewHandler(nil, store)
		r := chi.NewRouter()
		r.Put("/api/sync/files/{id}/blob", shared.Handler(h.putFileBlob))
		req := httptest.NewRequest("PUT", "/api/sync/files/"+fileID+"/blob?ext=pdf&mime=application/pdf", bytes.NewReader(body))
		req = req.WithContext(keyset.WithInfo(req.Context(), info))
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec, store
	}
	migrating, encrypted := keyset.Info{Exists: true, State: keyset.StateMigrating}, keyset.Info{Exists: true, State: keyset.StateEncrypted}

	// Plaintext account, real PDF: today's behaviour, thumbnail rendered.
	rec, store := put(keyset.Info{}, []byte("%PDF-1.7 ..."))
	if rec.Code != 200 || calls != 1 || store.puts["files/"+fileID+"/thumbnail.png"] == nil || !strings.Contains(rec.Body.String(), `"hasThumbnail":true`) {
		t.Fatalf("plaintext pdf: %d %s calls=%d", rec.Code, rec.Body.String(), calls)
	}
	for name, c := range map[string]struct {
		info keyset.Info
		body []byte
	}{
		"plaintext account, RVB1": {keyset.Info{}, []byte("RVB1 ciphertext")},
		"migrating, pdf bytes":    {migrating, []byte("%PDF-1.7 ...")},
		"encrypted, RVB1":         {encrypted, []byte("RVB1 ciphertext")},
	} {
		calls = 0
		rec, store := put(c.info, c.body)
		if rec.Code != 200 || calls != 0 || len(store.puts) != 1 || !strings.Contains(rec.Body.String(), `"hasThumbnail":false`) {
			t.Errorf("%s: %d %s calls=%d puts=%d", name, rec.Code, rec.Body.String(), calls, len(store.puts))
		}
	}
	rec, store = put(encrypted, []byte("%PDF-1.7 ..."))
	if rec.Code != http.StatusUnprocessableEntity || len(store.puts) != 0 {
		t.Fatalf("strict mode stored a plaintext blob: %d %v", rec.Code, store.puts)
	}
}
