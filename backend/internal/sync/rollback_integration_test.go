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
	svc := NewService(pool, nil, "http://test")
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
	// Files: plaintext name, and the storage key moves back to original.{ext}.
	pf := f
	pf.Name, pf.Ext, pf.MimeType, pf.SizeBytes = "report.pdf", "pdf", "application/pdf", 100
	fo, err := svc.Push(context.Background(), PushRequest{Files: []SyncFilePush{pf}}, PushOptions{Rollback: true})
	if err != nil || fo.Applied.Files != 1 {
		t.Fatalf("file rollback: %+v %v", fo, err)
	}
	var name, key string
	if err := pool.QueryRow(context.Background(), `SELECT name, storage_key FROM files WHERE id = $1`, fileID).Scan(&name, &key); err != nil {
		t.Fatal(err)
	}
	if name != "report.pdf" || key != "files/"+fileID+"/original.pdf" {
		t.Fatalf("file after rollback: %s %s", name, key)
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
