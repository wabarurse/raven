package sync

import (
	"context"
	"encoding/json"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/keyset/keysettest"
)

// Rollback ("decrypt my notes", plan §5.3 + the §9 state machine): plaintext
// replaces envelopes through X-Raven-Reencrypt: rollback, only while the keyset
// is "migrating". Refused in every other state, so nothing can force a
// downgrade of an encrypted account.

func rollbackPush(svc Service, n SyncNote) (PushResponse, error) {
	return svc.Push(context.Background(), PushRequest{Notes: []SyncNote{n}}, PushOptions{Rollback: true})
}

func TestRollbackRefusedOutsideMigrating(t *testing.T) {
	for _, state := range []string{"", keyset.StatePlaintext, keyset.StateEncrypted} {
		t.Run("state="+state, func(t *testing.T) {
			pool := syncTestDatabase(t)
			svc := NewService(pool, nil, "http://test")
			at := time.Date(2026, 10, 1, 8, 0, 0, 0, time.UTC)
			title, content := keysettest.Envelope(1, 5), keysettest.Envelope(1, 20)
			seedNote(t, svc, noteID, title, content, at, false)
			if state != "" {
				keysettest.Seed(t, pool, keysettest.Document(state, 1))
			}
			plain := "Plain"
			_, err := rollbackPush(svc, SyncNote{ID: noteID, Title: &plain, Content: "body", UpdatedAt: at})
			if appStatus(err) != http.StatusConflict || !strings.Contains(err.Error(), "migrating") {
				t.Fatalf("rollback in %q: %v", state, err)
			}
			if got := readNote(t, pool, noteID); got.content != content || got.title != title {
				t.Fatalf("refused rollback changed the row: %+v", got)
			}
			// Nor can the forward re-encrypt header carry plaintext.
			if _, err := svc.Push(context.Background(), PushRequest{Notes: []SyncNote{{ID: noteID, Title: &plain, Content: "body", UpdatedAt: at}}}, PushOptions{Reencrypt: true}); appStatus(err) != http.StatusUnprocessableEntity {
				t.Fatalf("forward re-encrypt with plaintext in %q: %v", state, err)
			}
		})
	}
}

func TestRollbackCompareAndSwapWhileMigrating(t *testing.T) {
	pool := syncTestDatabase(t)
	blobs := &memStorage{}
	svc := NewService(pool, blobs, "http://test")
	at := time.Date(2026, 10, 1, 8, 0, 0, 123456000, time.UTC)
	seedNote(t, svc, noteID, keysettest.Envelope(2, 5), keysettest.Envelope(2, 20), at, true)
	f := SyncFilePush{ID: fileID, Name: keysettest.Envelope(2, 30), Ext: "rvb", MimeType: "application/octet-stream", SizeBytes: 152, CreatedAt: at, UpdatedAt: at}
	if _, err := svc.Push(context.Background(), PushRequest{Files: []SyncFilePush{f}}); err != nil {
		t.Fatal(err)
	}
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 2, keysettest.Key{Kid: 1}, keysettest.Key{Kid: 2}))
	before := readNote(t, pool, noteID)
	plain := "Plan"

	// A different updated_at (a real edit meanwhile) → no-op.
	if out, err := rollbackPush(svc, SyncNote{ID: noteID, Title: &plain, Content: "body", UpdatedAt: at.Add(time.Second)}); err != nil || out.Applied.Notes != 0 {
		t.Fatalf("different ts: %+v %v", out, err)
	}
	// A pushed envelope is refused: the rollback carries plaintext only.
	env := keysettest.Envelope(2, 5)
	if _, err := rollbackPush(svc, SyncNote{ID: noteID, Title: &env, Content: "body", UpdatedAt: at}); appStatus(err) != http.StatusUnprocessableEntity {
		t.Fatalf("envelope in rollback: %v", err)
	}
	if _, err := rollbackPush(svc, SyncNote{ID: noteID, Content: "body", UpdatedAt: at}); appStatus(err) != http.StatusBadRequest {
		t.Fatalf("rollback without title: %v", err)
	}
	// Equal ts (ms precision) + stored envelope → plaintext back, clock kept.
	out, err := rollbackPush(svc, SyncNote{ID: noteID, Title: &plain, Content: "body", UpdatedAt: at.Truncate(time.Millisecond)})
	if err != nil || out.Applied.Notes != 1 || out.Notes[0].Content != "body" {
		t.Fatalf("rollback: %+v %v", out, err)
	}
	got := readNote(t, pool, noteID)
	if got.title != plain || !got.updated.Equal(before.updated) || got.revision <= before.revision || !got.td || !got.pinned {
		t.Fatalf("rollback row: before %+v after %+v", before, got)
	}
	// Already plaintext → no-op (a retry).
	if out, _ := rollbackPush(svc, SyncNote{ID: noteID, Title: &plain, Content: "other", UpdatedAt: at}); out.Applied.Notes != 0 || out.Notes[0].Content != "body" {
		t.Fatalf("retry: %+v", out)
	}
	// Files: plaintext name, and the storage key moves back to original.{ext}
	// — but only once that blob exists. After `api sweep -apply` the plaintext
	// original is gone: the rollback is refused until it is re-uploaded.
	pf := f
	pf.Name, pf.Ext, pf.MimeType, pf.SizeBytes, pf.HasThumbnail = "report.pdf", "pdf", "application/pdf", 100, true
	fileRow := func() (string, string, *string) {
		var name, key string
		var thumb *string
		if err := pool.QueryRow(context.Background(), `SELECT name, storage_key, thumbnail_key FROM files WHERE id = $1`, fileID).Scan(&name, &key, &thumb); err != nil {
			t.Fatal(err)
		}
		return name, key, thumb
	}
	_, err = svc.Push(context.Background(), PushRequest{Files: []SyncFilePush{pf}}, PushOptions{Rollback: true})
	if appStatus(err) != http.StatusConflict || !strings.Contains(err.Error(), "upload it first") {
		t.Fatalf("rollback onto a swept original: %v", err)
	}
	if name, key, _ := fileRow(); name != f.Name || key != "files/"+fileID+"/original.rvb" {
		t.Fatalf("refused file rollback changed the row: %s %s", name, key)
	}
	rvb := pf
	rvb.Ext = "rvb"
	if _, err := svc.Push(context.Background(), PushRequest{Files: []SyncFilePush{rvb}}, PushOptions{Rollback: true}); appStatus(err) != http.StatusUnprocessableEntity {
		t.Fatalf("rollback keeping ext rvb: %v", err)
	}
	// The rollback device re-uploads the plaintext (blobs first), then pushes.
	// The swept thumbnail isn't re-pointed at.
	blobs.puts = map[string][]byte{"files/" + fileID + "/original.pdf": []byte("%PDF")}
	fo, err := svc.Push(context.Background(), PushRequest{Files: []SyncFilePush{pf}}, PushOptions{Rollback: true})
	if err != nil || fo.Applied.Files != 1 {
		t.Fatalf("file rollback: %+v %v", fo, err)
	}
	if name, key, thumb := fileRow(); name != "report.pdf" || key != "files/"+fileID+"/original.pdf" || thumb != nil {
		t.Fatalf("file after rollback: %s %s %v", name, key, thumb)
	}
}

// The whole rollback over HTTP, as the desktop's "decrypt my notes" would run
// it: confirm the move to migrating, push plaintext back, end in plaintext,
// and an old client syncs again.
func TestRollbackEndToEnd(t *testing.T) {
	pool := syncTestDatabase(t)
	store := keyset.NewStore(pool)
	r := chi.NewRouter()
	r.Route("/api", func(api chi.Router) {
		api.Use(keyset.Gate(store.Info))
		keyset.NewHandler(store).RegisterRoutes(api)
		NewHandler(NewService(pool, &memStorage{}, "http://test"), &memStorage{}).RegisterRoutes(api)
	})
	crypto := map[string]string{keyset.CryptoHeader: "1"}
	putKeyset := func(state, ifMatch string, extra map[string]string) int {
		h := map[string]string{"If-Match": ifMatch}
		for k, v := range extra {
			h[k] = v
		}
		return send(r, "PUT", "/api/keyset", keysettest.Document(state, 1), h).Code
	}
	if putKeyset(keyset.StateMigrating, "0", nil) != 200 || putKeyset(keyset.StateEncrypted, "1", nil) != 200 {
		t.Fatal("setup keyset")
	}
	at := time.Date(2026, 10, 1, 8, 0, 0, 0, time.UTC)
	title, content := keysettest.Envelope(1, 5), keysettest.Envelope(1, 20)
	n := SyncNote{ID: noteID, Title: &title, Content: content, CreatedAt: at, UpdatedAt: at}
	if rec := send(r, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{n}}, crypto); rec.Code != 200 {
		t.Fatalf("encrypted push: %d %s", rec.Code, rec.Body.String())
	}
	plain := "Plan"
	rb := SyncNote{ID: noteID, Title: &plain, Content: "body", UpdatedAt: at}
	rollbackHeaders := map[string]string{keyset.CryptoHeader: "1", keyset.ReencryptHeader: "rollback"}
	if rec := send(r, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{rb}}, rollbackHeaders); rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "ROLLBACK_NOT_ALLOWED") {
		t.Fatalf("rollback while encrypted: %d %s", rec.Code, rec.Body.String())
	}
	if rec := send(r, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{rb}}, map[string]string{keyset.CryptoHeader: "1", keyset.ReencryptHeader: "2"}); rec.Code != http.StatusBadRequest {
		t.Fatalf("unknown re-encrypt value: %d", rec.Code)
	}
	if putKeyset(keyset.StatePlaintext, "2", nil) != http.StatusConflict || putKeyset(keyset.StateMigrating, "2", nil) != http.StatusConflict {
		t.Fatal("unconfirmed downgrade accepted")
	}
	if putKeyset(keyset.StateMigrating, "2", map[string]string{keyset.RollbackHeader: "1"}) != 200 {
		t.Fatal("confirmed rollback start refused")
	}
	if putKeyset(keyset.StatePlaintext, "3", nil) != http.StatusConflict {
		t.Fatal("plaintext with envelopes left accepted")
	}
	rec := send(r, "POST", "/api/sync/push", PushRequest{Notes: []SyncNote{rb}}, rollbackHeaders)
	var env struct {
		Data PushResponse `json:"data"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &env)
	if rec.Code != 200 || env.Data.Applied.Notes != 1 {
		t.Fatalf("rollback push: %d %s", rec.Code, rec.Body.String())
	}
	if putKeyset(keyset.StatePlaintext, "3", nil) != 200 {
		t.Fatal("rollback end refused")
	}
	// An old client (no X-Raven-Crypto) syncs again and reads plaintext.
	rec = send(r, "GET", "/api/sync/pull?cursor=0", nil, nil)
	if rec.Code != 200 || !strings.Contains(rec.Body.String(), `"content":"body"`) {
		t.Fatalf("old client after rollback: %d %s", rec.Code, rec.Body.String())
	}
}

// Review must-fix 2: a note whose real text starts with "rv1:" is plaintext
// everywhere on the server (one classifier, keyset.IsEnvelope): it rolls back,
// and it never blocks the move to plaintext.
func TestRollbackOfPlaintextThatStartsWithRv1(t *testing.T) {
	pool := syncTestDatabase(t)
	store := keyset.NewStore(pool)
	svc := NewService(pool, nil, "http://test")
	ctx := context.Background()
	if _, _, err := store.Put(ctx, 0, keysettest.Document(keyset.StateMigrating, 1), false); err != nil {
		t.Fatal(err)
	}
	at := time.Date(2026, 10, 1, 8, 0, 0, 0, time.UTC)
	// The migrator encrypted it; its plaintext was "rv1: release checklist".
	seedNote(t, svc, noteID, keysettest.Envelope(1, 5), keysettest.Envelope(1, 20), at, false)
	// A second note never got encrypted and still reads "rv1: draft".
	other := "1f2e3d4c-5b6a-4987-8a7b-6c5d4e3f2a1b"
	seedNote(t, svc, other, "rv1: draft", "rv1:also plain", at, false)

	legacy := "rv1: release checklist"
	out, err := rollbackPush(svc, SyncNote{ID: noteID, Title: &legacy, Content: "rv1:not-an-envelope body", UpdatedAt: at})
	if err != nil || out.Applied.Notes != 1 {
		t.Fatalf("rollback of rv1:-looking plaintext: %+v %v", out, err)
	}
	// The untouched rv1:-looking note isn't counted as ciphertext either.
	if _, _, err := store.Put(ctx, 1, keysettest.Document(keyset.StatePlaintext, 1), false); err != nil {
		t.Fatalf("rollback blocked by rv1:-looking plaintext: %v", err)
	}
	if got := readNote(t, pool, noteID); got.title != legacy {
		t.Fatalf("title = %q", got.title)
	}
}

// Review should-fix 7: with no keyset, text starting with "rv1:" behaves
// exactly as before E3 — a stale push still makes the server conflict copy.
func TestNoKeysetRv1TextKeepsTodaysConflictCopy(t *testing.T) {
	pool := syncTestDatabase(t)
	svc := NewService(pool, nil, "http://test")
	ctx := context.Background()
	base := time.Now().UTC().Add(-time.Hour).Truncate(time.Millisecond)
	title := "rv1: notes"
	n := SyncNote{ID: noteID, Title: &title, Content: "rv1: phone", CreatedAt: base, UpdatedAt: base}
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{n}}); err != nil {
		t.Fatal(err)
	}
	phone := n
	phone.BaseUpdatedAt = &base
	phone.Content = "rv1: phone edit"
	phone.UpdatedAt = base.Add(time.Second)
	if _, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{phone}}); err != nil {
		t.Fatal(err)
	}
	desk := phone
	desk.Content = "rv1: desktop edit"
	desk.UpdatedAt = base.Add(2 * time.Second)
	out, err := svc.Push(ctx, PushRequest{Notes: []SyncNote{desk}})
	if err != nil || out.Applied.Notes != 1 || out.Notes[0].Content != desk.Content {
		t.Fatalf("stale push of rv1: text: %+v %v", out, err)
	}
	var copies int
	_ = pool.QueryRow(ctx, `SELECT COUNT(*) FROM notes WHERE title LIKE '%conflict copy%' AND content = 'rv1: phone edit'`).Scan(&copies)
	if copies != 1 {
		t.Fatalf("expected today's conflict copy, got %d", copies)
	}
}

// Review should-fix 5: an encrypted file never points at the plaintext
// thumbnail, whatever hasThumbnail says — on a re-encrypt and on a normal push.
func TestEncryptedFileNeverKeepsAThumbnail(t *testing.T) {
	pool := syncTestDatabase(t)
	keysettest.Seed(t, pool, keysettest.Document(keyset.StateMigrating, 1))
	svc := NewService(pool, nil, "http://test")
	ctx := context.Background()
	at := time.Date(2026, 10, 1, 8, 0, 0, 0, time.UTC)
	f := SyncFilePush{ID: fileID, Name: "report.pdf", Ext: "pdf", MimeType: "application/pdf", SizeBytes: 100, HasThumbnail: true, CreatedAt: at, UpdatedAt: at}
	if _, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{f}}); err != nil {
		t.Fatal(err)
	}
	thumb := func() *string {
		var k *string
		if err := pool.QueryRow(ctx, `SELECT thumbnail_key FROM files WHERE id = $1`, fileID).Scan(&k); err != nil {
			t.Fatal(err)
		}
		return k
	}
	if thumb() == nil {
		t.Fatal("plaintext pdf lost its thumbnail")
	}
	enc := f
	enc.Name, enc.Ext = keysettest.Envelope(1, 30), "rvb" // hasThumbnail still true
	if out, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{enc}}, PushOptions{Reencrypt: true}); err != nil || out.Applied.Files != 1 {
		t.Fatalf("re-encrypt: %+v %v", out, err)
	}
	if k := thumb(); k != nil {
		t.Fatalf("re-encrypted file still points at %s", *k)
	}
	newer := enc
	newer.Name = keysettest.Envelope(1, 31)
	newer.UpdatedAt = at.Add(time.Minute)
	if _, err := svc.Push(ctx, PushRequest{Files: []SyncFilePush{newer}}); err != nil {
		t.Fatal(err)
	}
	if k := thumb(); k != nil {
		t.Fatalf("encrypted push set thumbnail %s", *k)
	}
}
