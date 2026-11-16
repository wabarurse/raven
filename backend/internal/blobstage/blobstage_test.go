package blobstage

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/shared"
)

// memStorage is an in-memory bucket that can "crash": fail(op, src, dst)
// returns whether to fail before doing the operation, or after doing it (the
// write landed but the caller never heard back, like a process dying).
type memStorage struct {
	mu       sync.Mutex
	objects  map[string][]byte
	modified map[string]time.Time
	fail     func(op, src, dst string) (before, after bool)
}

var errCrash = errors.New("simulated crash")

func newMem() *memStorage { return &memStorage{objects: map[string][]byte{}} }

func (m *memStorage) check(op, src, dst string) (bool, bool) {
	if m.fail == nil {
		return false, false
	}
	return m.fail(op, src, dst)
}

func (m *memStorage) PutObject(_ context.Context, key string, data []byte, _ string) error {
	before, after := m.check("put", "", key)
	if before {
		return errCrash
	}
	m.mu.Lock()
	m.objects[key] = append([]byte(nil), data...)
	m.mu.Unlock()
	if after {
		return errCrash
	}
	return nil
}

func (m *memStorage) CopyObject(_ context.Context, src, dst string) error {
	before, after := m.check("copy", src, dst)
	if before {
		return errCrash
	}
	m.mu.Lock()
	data, ok := m.objects[src]
	if ok {
		m.objects[dst] = append([]byte(nil), data...)
	}
	m.mu.Unlock()
	if !ok {
		return errors.New("copy: no such key " + src)
	}
	if after {
		return errCrash
	}
	return nil
}

func (m *memStorage) DeleteObject(_ context.Context, key string) error {
	before, after := m.check("delete", "", key)
	if before {
		return errCrash
	}
	m.mu.Lock()
	delete(m.objects, key)
	m.mu.Unlock()
	if after {
		return errCrash
	}
	return nil
}

func (m *memStorage) ObjectETag(_ context.Context, key string) (string, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	v, ok := m.objects[key]
	if !ok {
		return "", false, nil
	}
	sum := md5.Sum(v)
	return `"` + hex.EncodeToString(sum[:]) + `"`, true, nil
}

// ListObjects reports every object as last modified now (or at m.modified),
// enough for the sweep's age threshold.
func (m *memStorage) ListObjects(_ context.Context, prefix string) ([]shared.ObjectInfo, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []shared.ObjectInfo
	for k := range m.objects {
		if strings.HasPrefix(k, prefix) {
			mod, ok := m.modified[k]
			if !ok {
				mod = time.Now()
			}
			out = append(out, shared.ObjectInfo{Key: k, LastModified: mod})
		}
	}
	return out, nil
}

func (m *memStorage) get(key string) (string, bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	v, ok := m.objects[key]
	return string(v), ok
}

const (
	fileID  = "0b6c1f9e-2f7e-4c55-9f1f-0a1b2c3d4e5f"
	liveKey = "files/" + fileID + "/original.rvb"
	stageA  = "11111111-2222-4333-8444-555555555555"
	stageB  = "66666666-7777-4888-9999-aaaaaaaaaaaa"
	oldBlob = "RVB1-old-ciphertext"
	newBlob = "RVB1-new-ciphertext"
)

// setup: an encrypted account with one file whose live blob holds the old
// ciphertext.
func setup(t *testing.T, state string) (*pgxpool.Pool, *memStorage) {
	t.Helper()
	pool := keysettest.Database(t)
	keysettest.Seed(t, pool, keysettest.Document(state, 1))
	if _, err := pool.Exec(context.Background(),
		`INSERT INTO files (id, name, storage_key, mime_type, size_bytes) VALUES ($1, $2, $3, 'application/octet-stream', 19)`,
		fileID, keysettest.Envelope(1, 20), liveKey); err != nil {
		t.Fatal(err)
	}
	mem := newMem()
	mem.objects[liveKey] = []byte(oldBlob)
	return pool, mem
}

func code(err error) string {
	var appErr *shared.AppError
	if errors.As(err, &appErr) {
		return appErr.Code
	}
	if err == nil {
		return ""
	}
	return "error: " + err.Error()
}

func expectObjects(t *testing.T, mem *memStorage, want map[string]string) {
	t.Helper()
	for key, v := range want {
		got, ok := mem.get(key)
		switch {
		case v == "" && ok:
			t.Errorf("%s should not exist (holds %q)", key, got)
		case v != "" && got != v:
			t.Errorf("%s = %q (exists=%v), want %q", key, got, ok, v)
		}
	}
}

func TestStageCommitFinish(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	svc := NewService(pool, mem)
	ctx := context.Background()

	st, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob))
	if err != nil || st.State != StateStaged || st.SizeBytes != int64(len(newBlob)) || len(st.SHA256) != 64 {
		t.Fatalf("put: %+v %v", st, err)
	}
	// Staging never touches the live object.
	expectObjects(t, mem, map[string]string{liveKey: oldBlob, newKey(stageA): newBlob})
	// A retried upload replaces the staged bytes.
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob+"!")); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}

	st, err = svc.Commit(ctx, stageA)
	if err != nil || st.State != StateCommitted || !st.HasOld {
		t.Fatalf("commit: %+v %v", st, err)
	}
	// New bytes live, old kept, staged copy gone.
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): oldBlob, newKey(stageA): ""})
	// Commit again: no-op.
	if st, err := svc.Commit(ctx, stageA); err != nil || st.State != StateCommitted {
		t.Fatalf("second commit: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): oldBlob})
	// Committed stages can't take new bytes or be aborted.
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); code(err) != "STAGE_STATE" {
		t.Fatalf("restage after commit: %v", err)
	}
	if _, err := svc.Abort(ctx, stageA); code(err) != "STAGE_STATE" {
		t.Fatalf("abort after commit: %v", err)
	}

	// The client confirmed the new blob: only now does the old one go.
	st, err = svc.Finish(ctx, stageA)
	if err != nil || st.State != StateFinished {
		t.Fatalf("finish: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): ""})
	if st, err := svc.Finish(ctx, stageA); err != nil || st.State != StateFinished {
		t.Fatalf("second finish: %+v %v", st, err)
	}
}

func TestFinishOnlyAfterCommit(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	svc := NewService(pool, mem)
	ctx := context.Background()
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Finish(ctx, stageA); code(err) != "STAGE_STATE" {
		t.Fatalf("finish before commit: %v", err)
	}
	expectObjects(t, mem, map[string]string{liveKey: oldBlob, newKey(stageA): newBlob})
}

// The crash the brief names: the device dies after staging, before commit.
// A fresh process (new Service) sees the stage, the live object is untouched,
// and the commit completes.
func TestCrashBetweenStageAndCommit(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	ctx := context.Background()
	if _, err := NewService(pool, mem).Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	// …crash, restart…
	restarted := NewService(pool, mem)
	st, err := restarted.Get(ctx, stageA)
	if err != nil || st.State != StateStaged || st.Key != liveKey {
		t.Fatalf("resume: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: oldBlob})
	if st, err := restarted.Commit(ctx, stageA); err != nil || st.State != StateCommitted {
		t.Fatalf("commit after restart: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): oldBlob})
}

// Crashes inside Commit, at every storage step, before and after the write
// lands. The retry always ends committed with the new bytes live and the
// ORIGINAL bytes in the backup (never the new ones).
func TestCrashAtEveryCommitStepResumes(t *testing.T) {
	steps := []struct {
		name          string
		op, src, dst  string
		before, after bool
		wantState     string
		wantLive      string
	}{
		{"backup copy fails before", "copy", liveKey, oldKey(stageA), true, false, StateStaged, oldBlob},
		{"backup copy lands, no reply", "copy", liveKey, oldKey(stageA), false, true, StateStaged, oldBlob},
		{"swap copy fails before", "copy", newKey(stageA), liveKey, true, false, StateBackedUp, oldBlob},
		{"swap copy lands, no reply", "copy", newKey(stageA), liveKey, false, true, StateBackedUp, newBlob},
		{"staged delete fails", "delete", "", newKey(stageA), true, false, StateCommitted, newBlob},
	}
	for _, s := range steps {
		t.Run(s.name, func(t *testing.T) {
			pool, mem := setup(t, keyset.StateEncrypted)
			ctx := context.Background()
			svc := NewService(pool, mem)
			if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
				t.Fatal(err)
			}
			crashed := false
			mem.fail = func(op, src, dst string) (bool, bool) {
				if !crashed && op == s.op && src == s.src && dst == s.dst {
					crashed = true
					return s.before, s.after
				}
				return false, false
			}
			if _, err := svc.Commit(ctx, stageA); !errors.Is(err, errCrash) {
				t.Fatalf("expected the simulated crash, got %v", err)
			}
			st, err := svc.Get(ctx, stageA)
			if err != nil || st.State != s.wantState {
				t.Fatalf("state after crash: %+v %v, want %s", st, err, s.wantState)
			}
			expectObjects(t, mem, map[string]string{liveKey: s.wantLive})
			// Resume.
			st, err = NewService(pool, mem).Commit(ctx, stageA)
			if err != nil || st.State != StateCommitted {
				t.Fatalf("resume: %+v %v", st, err)
			}
			expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): oldBlob, newKey(stageA): ""})
			if _, err := svc.Finish(ctx, stageA); err != nil {
				t.Fatal(err)
			}
			expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): ""})
		})
	}
}

// Aborting a stage whose commit crashed after the swap landed restores the
// old live object from the backup.
func TestAbortRestoresTheLiveObject(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	ctx := context.Background()
	svc := NewService(pool, mem)
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	mem.fail = func(op, src, dst string) (bool, bool) { return false, op == "copy" && dst == liveKey }
	if _, err := svc.Commit(ctx, stageA); !errors.Is(err, errCrash) {
		t.Fatal(err)
	}
	mem.fail = nil
	expectObjects(t, mem, map[string]string{liveKey: newBlob}) // swapped, not recorded
	st, err := svc.Abort(ctx, stageA)
	if err != nil || st.State != StateAborted {
		t.Fatalf("abort: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: oldBlob, newKey(stageA): "", oldKey(stageA): ""})
	if st, err := svc.Abort(ctx, stageA); err != nil || st.State != StateAborted {
		t.Fatalf("second abort: %+v %v", st, err)
	}
	if _, err := svc.Commit(ctx, stageA); code(err) != "STAGE_STATE" {
		t.Fatalf("commit after abort: %v", err)
	}
	// A plain staged abort leaves live alone.
	if _, err := svc.Put(ctx, stageB, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Abort(ctx, stageB); err != nil {
		t.Fatal(err)
	}
	expectObjects(t, mem, map[string]string{liveKey: oldBlob, newKey(stageB): ""})
}

// Only the encrypted state stages or commits (SPEC §5.7: the re-key runs on
// an encrypted account); everything is checked before storage is written.
func TestStagingStatesAndValidation(t *testing.T) {
	ctx := context.Background()
	for _, state := range []string{keyset.StatePlaintext, keyset.StateMigrating} {
		pool, mem := setup(t, state)
		svc := NewService(pool, mem)
		if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); code(err) != "STAGING_NOT_ALLOWED" {
			t.Errorf("%s put: %v", state, err)
		}
		if _, ok := mem.get(newKey(stageA)); ok {
			t.Errorf("%s: refused stage still wrote storage", state)
		}
	}
	pool, mem := setup(t, keyset.StateEncrypted)
	svc := NewService(pool, mem)
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	// The account leaves "encrypted" mid-way: commit is refused, live intact.
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	if _, err := svc.Commit(ctx, stageA); code(err) != "STAGING_NOT_ALLOWED" {
		t.Fatalf("commit outside encrypted: %v", err)
	}
	expectObjects(t, mem, map[string]string{liveKey: oldBlob})
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateEncrypted, 1))

	for name, c := range map[string]struct {
		id, key, body, want string
	}{
		"not RVB1":           {stageB, liveKey, "%PDF", "ENCRYPTION_REQUIRED"},
		"bad id":             {"nope", liveKey, newBlob, "VALIDATION"},
		"arbitrary key":      {stageB, "staging/" + stageA + "/new", newBlob, "VALIDATION"},
		"unreferenced key":   {stageB, "files/" + stageA + "/original.rvb", newBlob, "VALIDATION"},
		"open stage exists":  {stageB, liveKey, newBlob, "STAGE_IN_PROGRESS"},
		"id for another key": {stageA, "files/" + stageA + "/original.rvb", newBlob, "VALIDATION"},
	} {
		if _, err := svc.Put(ctx, c.id, c.key, []byte(c.body)); code(err) != c.want {
			t.Errorf("%s: %v, want %s", name, err, c.want)
		}
	}
	// After A commits, a new stage for the same object is fine.
	if _, err := svc.Commit(ctx, stageA); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Put(ctx, stageB, liveKey, []byte(newBlob+"2")); err != nil {
		t.Fatalf("stage after commit: %v", err)
	}
	if _, err := svc.Get(ctx, "33333333-2222-4333-8444-555555555555"); code(err) != "NOT_FOUND" {
		t.Fatalf("unknown stage: %v", err)
	}
}

func TestHnoteBlobsCanBeStaged(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	ctx := context.Background()
	hnote, page := "00000000-0000-4000-8000-0000000000e3", "00000000-0000-4000-8000-0000000000f1"
	drawing := "hnotes/" + hnote + "/pages/" + page + "/drawing"
	if _, err := pool.Exec(ctx, `INSERT INTO hnotes (id, title) VALUES ($1, $2)`, hnote, keysettest.Envelope(1, 5)); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO hnote_pages (id, hnote_id, position, drawing_key) VALUES ($1, $2, 0, $3)`, page, hnote, drawing); err != nil {
		t.Fatal(err)
	}
	mem.objects[drawing] = []byte(oldBlob)
	svc := NewService(pool, mem)
	if _, err := svc.Put(ctx, stageA, drawing, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Commit(ctx, stageA); err != nil {
		t.Fatal(err)
	}
	expectObjects(t, mem, map[string]string{drawing: newBlob, oldKey(stageA): oldBlob})
	// A page key nothing references is refused.
	if _, err := svc.Put(ctx, stageB, "hnotes/"+hnote+"/pages/"+page+"/background.png", []byte(newBlob)); code(err) != "VALIDATION" {
		t.Fatalf("unreferenced background: %v", err)
	}
}

// The routes sit behind the token and the X-Raven-Crypto gate (production wiring).
func TestStagedRoutesNeedTokenAndCryptoHeader(t *testing.T) {
	pool, mem := setup(t, keyset.StateEncrypted)
	r := chi.NewRouter()
	r.Use(shared.RequireAPIToken("tok"))
	r.Route("/api", func(api chi.Router) {
		api.Use(keyset.Gate(keyset.NewStore(pool).Info))
		NewHandler(NewService(pool, mem)).RegisterRoutes(api)
	})
	do := func(method, path, body string, headers map[string]string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		for k, v := range headers {
			req.Header.Set(k, v)
		}
		rec := httptest.NewRecorder()
		r.ServeHTTP(rec, req)
		return rec
	}
	path := "/api/sync/staged-blobs/" + stageA
	put := path + "?key=" + liveKey
	if rec := do("PUT", put, newBlob, map[string]string{keyset.CryptoHeader: "1"}); rec.Code != 401 {
		t.Fatalf("no token: %d", rec.Code)
	}
	auth := map[string]string{"Authorization": "Bearer tok"}
	if rec := do("PUT", put, newBlob, auth); rec.Code != http.StatusUpgradeRequired {
		t.Fatalf("no crypto header: %d", rec.Code)
	}
	auth[keyset.CryptoHeader] = "1"
	for _, step := range []struct {
		method, path, body string
		want               int
		state              string
	}{
		{"PUT", put, newBlob, 200, StateStaged},
		{"GET", path, "", 200, StateStaged},
		{"POST", path + "/commit", "", 200, StateCommitted},
		{"POST", path + "/commit", "", 200, StateCommitted},
		{"DELETE", path + "/old", "", 200, StateFinished},
		{"DELETE", path, "", http.StatusConflict, ""},
	} {
		rec := do(step.method, step.path, step.body, auth)
		if rec.Code != step.want || (step.state != "" && !strings.Contains(rec.Body.String(), `"state":"`+step.state+`"`)) {
			t.Fatalf("%s %s: %d %s", step.method, step.path, rec.Code, rec.Body.String())
		}
	}
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageA): "", newKey(stageA): ""})
}

// Should-fix 3: another device's upload between stage and commit is never
// overwritten — commit answers LIVE_CHANGED, abort leaves it alone.
func TestConcurrentUploadIsNeverLost(t *testing.T) {
	ctx := context.Background()
	other := "RVB1-another-device"

	// Upload lands after staging, before commit.
	pool, mem := setup(t, keyset.StateEncrypted)
	svc := NewService(pool, mem)
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	mem.objects[liveKey] = []byte(other)
	if _, err := svc.Commit(ctx, stageA); code(err) != "LIVE_CHANGED" {
		t.Fatalf("commit over a concurrent upload: %v", err)
	}
	expectObjects(t, mem, map[string]string{liveKey: other})
	if _, err := svc.Abort(ctx, stageA); err != nil {
		t.Fatal(err)
	}
	expectObjects(t, mem, map[string]string{liveKey: other, newKey(stageA): ""})

	// Upload lands between backup and swap.
	pool, mem = setup(t, keyset.StateEncrypted)
	svc = NewService(pool, mem)
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	mem.fail = func(op, src, dst string) (bool, bool) {
		if op == "copy" && dst == liveKey {
			return true, false // crash right before the swap
		}
		return false, false
	}
	if _, err := svc.Commit(ctx, stageA); !errors.Is(err, errCrash) {
		t.Fatal(err)
	}
	mem.fail = nil
	mem.objects[liveKey] = []byte(other)
	if _, err := svc.Commit(ctx, stageA); code(err) != "LIVE_CHANGED" {
		t.Fatalf("resumed commit over a concurrent upload: %v", err)
	}
	if _, err := svc.Abort(ctx, stageA); err != nil {
		t.Fatal(err)
	}
	expectObjects(t, mem, map[string]string{liveKey: other, oldKey(stageA): "", newKey(stageA): ""})

	// Re-staging refreshes the expected live object, so the retry works.
	if _, err := svc.Put(ctx, stageB, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	if st, err := svc.Commit(ctx, stageB); err != nil || st.State != StateCommitted {
		t.Fatalf("re-staged commit: %+v %v", st, err)
	}
	expectObjects(t, mem, map[string]string{liveKey: newBlob, oldKey(stageB): other})
}

// Should-fix 4: the leftovers sweep — dry run by default, age threshold,
// safe to rerun, never drops a committed stage's old ciphertext, and deletes
// plaintext originals/thumbnails only of encrypted files in state encrypted.
func TestSweep(t *testing.T) {
	ctx := context.Background()
	pool, mem := setup(t, keyset.StateEncrypted)
	svc := NewService(pool, mem)
	now := time.Now().Add(48 * time.Hour) // everything below is "two days old"
	if _, err := svc.Put(ctx, stageA, liveKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	// A committed stage (old kept) on another file, and a stuck one on liveKey.
	otherID := "1f2e3d4c-5b6a-4987-8a7b-6c5d4e3f2a1b"
	otherKey := "files/" + otherID + "/original.rvb"
	if _, err := pool.Exec(ctx, `INSERT INTO files (id, name, storage_key, mime_type, size_bytes) VALUES ($1, $2, $3, 'application/octet-stream', 1)`, otherID, keysettest.Envelope(1, 9), otherKey); err != nil {
		t.Fatal(err)
	}
	mem.objects[otherKey] = []byte(oldBlob)
	if _, err := svc.Put(ctx, stageB, otherKey, []byte(newBlob)); err != nil {
		t.Fatal(err)
	}
	if _, err := svc.Commit(ctx, stageB); err != nil {
		t.Fatal(err)
	}
	// Leftovers: an orphan staging object, plaintext original + thumbnail of
	// the encrypted file, and a plaintext file's objects (never touched).
	orphan := "staging/99999999-9999-4999-8999-999999999999/new"
	mem.objects[orphan] = []byte("x")
	mem.objects["files/"+fileID+"/original.pdf"] = []byte("%PDF plaintext")
	mem.objects["files/"+fileID+"/thumbnail.png"] = []byte("png")
	plainID := "aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee"
	if _, err := pool.Exec(ctx, `INSERT INTO files (id, name, storage_key, mime_type, size_bytes) VALUES ($1, 'notes.txt', $2, 'text/plain', 1)`, plainID, "files/"+plainID+"/original.txt"); err != nil {
		t.Fatal(err)
	}
	mem.objects["files/"+plainID+"/original.txt"] = []byte("hello")
	mem.objects["files/"+plainID+"/thumbnail.png"] = []byte("png")

	if _, err := svc.Sweep(ctx, mem, SweepOptions{OlderThan: time.Minute, Now: now}); err == nil {
		t.Fatal("a threshold under an hour must be refused")
	}
	// Too young: nothing.
	rep, err := svc.Sweep(ctx, mem, SweepOptions{OlderThan: 72 * time.Hour, Now: now, Apply: true})
	if err != nil || len(rep.AbortedStages)+len(rep.DeletedFiles) != 0 {
		t.Fatalf("young sweep: %+v %v", rep, err)
	}
	before := len(mem.objects)
	dry, err := svc.Sweep(ctx, mem, SweepOptions{OlderThan: 24 * time.Hour, Now: now})
	if err != nil || len(dry.AbortedStages) != 1 || len(dry.DeletedFiles) != 2 || len(mem.objects) != before {
		t.Fatalf("dry run: %+v %v (objects %d → %d)", dry, err, before, len(mem.objects))
	}
	rep, err = svc.Sweep(ctx, mem, SweepOptions{OlderThan: 24 * time.Hour, Now: now, Apply: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(rep.AbortedStages) != 1 || rep.AbortedStages[0] != stageA || len(rep.KeptCommitted) != 1 {
		t.Fatalf("sweep stages: %+v", rep)
	}
	expectObjects(t, mem, map[string]string{
		liveKey:                               oldBlob, // stuck stage aborted, live untouched
		newKey(stageA):                        "",
		orphan:                                "",
		otherKey:                              newBlob,
		oldKey(stageB):                        oldBlob, // waits for the client's finish
		"files/" + fileID + "/original.pdf":   "",
		"files/" + fileID + "/thumbnail.png":  "",
		"files/" + plainID + "/original.txt":  "hello",
		"files/" + plainID + "/thumbnail.png": "png",
	})
	if st, _ := svc.Get(ctx, stageA); st.State != StateAborted {
		t.Fatalf("stuck stage: %+v", st)
	}
	// Rerun: nothing more to do.
	rep, err = svc.Sweep(ctx, mem, SweepOptions{OlderThan: 24 * time.Hour, Now: now, Apply: true})
	if err != nil || len(rep.AbortedStages)+len(rep.DeletedStaging)+len(rep.DeletedFiles) != 0 {
		t.Fatalf("rerun: %+v %v", rep, err)
	}
	// Outside "encrypted" the plaintext originals are never swept.
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	mem.objects["files/"+fileID+"/original.pdf"] = []byte("%PDF plaintext")
	if rep, _ := svc.Sweep(ctx, mem, SweepOptions{OlderThan: 24 * time.Hour, Now: now, Apply: true}); len(rep.DeletedFiles) != 0 {
		t.Fatalf("migrating sweep deleted files: %+v", rep)
	}
}

// Re-review low 2: the sweep deletes only objects no file row references; a
// pre-fix encrypted row whose thumbnail_key still points at thumbnail.png
// keeps it.
func TestSweepKeepsReferencedObjects(t *testing.T) {
	ctx := context.Background()
	pool, mem := setup(t, keyset.StateEncrypted)
	thumb := "files/" + fileID + "/thumbnail.png"
	if _, err := pool.Exec(ctx, `UPDATE files SET thumbnail_key = $1 WHERE id = $2`, thumb, fileID); err != nil {
		t.Fatal(err)
	}
	mem.objects[thumb] = []byte("png")
	mem.objects["files/"+fileID+"/original.pdf"] = []byte("%PDF plaintext")
	rep, err := NewService(pool, mem).Sweep(ctx, mem, SweepOptions{OlderThan: 24 * time.Hour, Now: time.Now().Add(48 * time.Hour), Apply: true})
	if err != nil {
		t.Fatal(err)
	}
	if len(rep.DeletedFiles) != 1 || rep.DeletedFiles[0] != "files/"+fileID+"/original.pdf" {
		t.Fatalf("deleted %v", rep.DeletedFiles)
	}
	expectObjects(t, mem, map[string]string{thumb: "png", liveKey: oldBlob})
}
