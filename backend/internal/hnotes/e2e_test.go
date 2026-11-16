package hnotes

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/shared"
)

// E3 of the E2E plan for handwritten notes: strict titles, the re-encrypt
// compare-and-swap, RVB1-only blobs in strict mode, and no server PDF import.

func status(err error) int {
	var appErr *shared.AppError
	if errors.As(err, &appErr) {
		return appErr.Status
	}
	return 0
}

func hnoteRow(t *testing.T, pool *pgxpool.Pool, id string) (string, time.Time) {
	t.Helper()
	var title string
	var updated time.Time
	if err := pool.QueryRow(context.Background(), `SELECT title, updated_at FROM hnotes WHERE id = $1`, id).Scan(&title, &updated); err != nil {
		t.Fatal(err)
	}
	return title, updated
}

const hnoteID = "00000000-0000-4000-8000-0000000000e3"

func TestHnoteStrictModeTitles(t *testing.T) {
	pool := hnoteTestDatabase(t)
	ctx := context.Background()
	sync := NewSyncService(pool, NewService(NewRepository(pool), nil, "http://test"))
	now := time.Now().UTC().Truncate(time.Millisecond)
	plain := "Sketches"
	push := func(title *string) error {
		_, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: title, CreatedAt: now, UpdatedAt: now}}})
		return err
	}
	// Plaintext / migrating accounts: unchanged.
	if err := push(&plain); err != nil {
		t.Fatal(err)
	}
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	if err := push(&plain); err != nil {
		t.Fatalf("migrating refused plaintext: %v", err)
	}
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateEncrypted, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}))
	retired, unknown, good := keysettest.Envelope(1, 6), keysettest.Envelope(5, 6), keysettest.Envelope(2, 6)
	for name, title := range map[string]*string{"plain": &plain, "retired kid": &retired, "unknown kid": &unknown} {
		if err := push(title); status(err) != http.StatusUnprocessableEntity {
			t.Errorf("%s: %v", name, err)
		}
	}
	if err := push(&good); err != nil {
		t.Fatalf("envelope refused: %v", err)
	}
	if err := push(nil); err != nil {
		t.Fatalf("nil title (keeps the server's) refused: %v", err)
	}
	if title, _ := hnoteRow(t, pool, hnoteID); title != good {
		t.Fatalf("title = %q", title)
	}
}

func TestHnoteReencryptCompareAndSwap(t *testing.T) {
	pool := hnoteTestDatabase(t)
	ctx := context.Background()
	sync := NewSyncService(pool, NewService(NewRepository(pool), nil, "http://test"))
	now := time.Now().UTC().Truncate(time.Millisecond)
	plain := "Sketches"
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &plain, CreatedAt: now, UpdatedAt: now}}}); err != nil {
		t.Fatal(err)
	}
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 2, keysettest.Key{Kid: 1}, keysettest.Key{Kid: 2}))
	_, stamped := hnoteRow(t, pool, hnoteID)
	re := func(title string, ts time.Time) SyncPushResponse {
		t.Helper()
		out, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &title, UpdatedAt: ts}}}, SyncPushOptions{Reencrypt: true})
		if err != nil {
			t.Fatal(err)
		}
		return out
	}
	if out := re(keysettest.Envelope(1, 6), stamped.Add(time.Second)); out.Applied.Hnotes != 0 {
		t.Fatal("different ts applied")
	}
	t1 := keysettest.Envelope(1, 6)
	if out := re(t1, stamped); out.Applied.Hnotes != 1 {
		t.Fatal("equal ts + plaintext not replaced")
	}
	title, updated := hnoteRow(t, pool, hnoteID)
	if title != t1 || !updated.Equal(stamped) {
		t.Fatalf("after re-encrypt: %q %v (was %v)", title, updated, stamped)
	}
	if out := re(keysettest.Envelope(1, 6), stamped); out.Applied.Hnotes != 0 {
		t.Fatal("same kid re-applied")
	}
	t2 := keysettest.Envelope(2, 6)
	if out := re(t2, stamped); out.Applied.Hnotes != 1 {
		t.Fatal("newer kid not replaced")
	}
	if title, updated := hnoteRow(t, pool, hnoteID); title != t2 || !updated.Equal(stamped) {
		t.Fatalf("after re-key: %q %v", title, updated)
	}
	// A re-encrypt manifest carries hnote rows (with envelope titles) only.
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &t2, UpdatedAt: stamped}}, Pages: []SyncPage{{ID: "p", HnoteID: hnoteID}}}, SyncPushOptions{Reencrypt: true}); status(err) != http.StatusBadRequest {
		t.Fatalf("re-encrypt with pages: %v", err)
	}
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &plain, UpdatedAt: stamped}}}, SyncPushOptions{Reencrypt: true}); status(err) != http.StatusUnprocessableEntity {
		t.Fatalf("re-encrypt with plaintext title: %v", err)
	}
	// An ordinary push still behaves as today (trigger stamps a new updated_at).
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &t2, CreatedAt: now, UpdatedAt: now}}}); err != nil {
		t.Fatal(err)
	}
	if _, updated := hnoteRow(t, pool, hnoteID); !updated.After(stamped) {
		t.Fatal("ordinary push no longer stamps updated_at")
	}
}

type memStore struct{ puts map[string][]byte }

func (m *memStore) PutObject(_ context.Context, key string, data []byte, _ string) error {
	if m.puts == nil {
		m.puts = map[string][]byte{}
	}
	m.puts[key] = data
	return nil
}
func (m *memStore) PublicURL(key string) string { return "http://test/" + key }
func (m *memStore) GetObject(context.Context, string) ([]byte, string, error) {
	return nil, "", errors.New("unused")
}

func TestHnoteBlobUploadsStrictMode(t *testing.T) {
	put := func(info keyset.Info, path string, body []byte) (int, int) {
		store := &memStore{}
		h := NewSyncHandler(nil, store)
		r := chi.NewRouter()
		h.RegisterRoutes(r)
		req := httptest.NewRequest("PUT", path, bytes.NewReader(body))
		req = req.WithContext(keyset.WithInfo(req.Context(), info))
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec.Code, len(store.puts)
	}
	encrypted := keyset.Info{Exists: true, State: keyset.StateEncrypted}
	migrating := keyset.Info{Exists: true, State: keyset.StateMigrating}
	for _, path := range []string{"/hnotes/h/pages/p/blobs/drawing", "/hnotes/h/pages/p/blobs/preview", "/hnotes/h/pages/p/blobs/images/i"} {
		for _, info := range []keyset.Info{{}, migrating} {
			if code, n := put(info, path, []byte("\x89PNG")); code != 200 || n != 1 {
				t.Errorf("%s %q plaintext blob: %d", path, info.State, code)
			}
		}
		if code, n := put(encrypted, path, []byte("\x89PNG")); code != http.StatusUnprocessableEntity || n != 0 {
			t.Errorf("%s strict plaintext blob: %d stored=%d", path, code, n)
		}
		if code, n := put(encrypted, path, []byte("RVB1....")); code != 200 || n != 1 {
			t.Errorf("%s strict RVB1 blob: %d", path, code)
		}
	}
}

func TestImportPDFRefusesEncryptedBlobs(t *testing.T) {
	pool := hnoteTestDatabase(t)
	svc := NewService(NewRepository(pool), nil, "http://test")
	h, err := svc.Create(context.Background(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := svc.ImportPDF(context.Background(), h.ID, []byte("RVB1 ciphertext")); status(err) != http.StatusBadRequest {
		t.Fatalf("RVB1 import: %v", err)
	}
}

func TestHnoteRollbackOnlyWhileMigrating(t *testing.T) {
	pool := hnoteTestDatabase(t)
	ctx := context.Background()
	sync := NewSyncService(pool, NewService(NewRepository(pool), nil, "http://test"))
	now := time.Now().UTC().Truncate(time.Millisecond)
	enc := keysettest.Envelope(1, 6)
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &enc, CreatedAt: now, UpdatedAt: now}}}); err != nil {
		t.Fatal(err)
	}
	_, stamped := hnoteRow(t, pool, hnoteID)
	plain := "Sketches"
	rb := func() (SyncPushResponse, error) {
		return sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &plain, UpdatedAt: stamped}}}, SyncPushOptions{Rollback: true})
	}
	for _, state := range []string{"", keyset.StatePlaintext, keyset.StateEncrypted} {
		if state != "" {
			keysettest.Seed(t, pool, keysettest.Document(state, 1))
		}
		if _, err := rb(); status(err) != http.StatusConflict {
			t.Fatalf("rollback in %q: %v", state, err)
		}
	}
	if title, _ := hnoteRow(t, pool, hnoteID); title != enc {
		t.Fatal("refused rollback changed the title")
	}
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	if _, err := sync.Push(ctx, SyncPushRequest{Hnotes: []SyncHnote{{ID: hnoteID, Title: &enc, UpdatedAt: stamped}}}, SyncPushOptions{Rollback: true}); status(err) != http.StatusUnprocessableEntity {
		t.Fatalf("envelope in rollback: %v", err)
	}
	out, err := rb()
	if err != nil || out.Applied.Hnotes != 1 {
		t.Fatalf("rollback: %+v %v", out, err)
	}
	if title, updated := hnoteRow(t, pool, hnoteID); title != plain || !updated.Equal(stamped) {
		t.Fatalf("after rollback: %q %v", title, updated)
	}
	if out, _ := rb(); out.Applied.Hnotes != 0 {
		t.Fatal("rollback retry re-applied")
	}
}
