package keyset

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/shared"
)

const testToken = "test-token"

// keysetRouter is the production wiring of /api/keyset: bearer token at the
// root, the gate and the routes inside /api.
func keysetRouter(t *testing.T) (http.Handler, *Store) {
	pool := keysettest.Database(t)
	store := NewStore(pool)
	r := chi.NewRouter()
	r.Use(shared.RequireAPIToken(testToken))
	r.Route("/api", func(api chi.Router) {
		api.Use(Gate(store.Info))
		NewHandler(store).RegisterRoutes(api)
	})
	return r, store
}

func call(h http.Handler, method, body string, headers map[string]string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, "/api/keyset", strings.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+testToken)
	for k, v := range headers {
		if v == "" {
			req.Header.Del(k)
		} else {
			req.Header.Set(k, v)
		}
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

func dataOf(t *testing.T, rec *httptest.ResponseRecorder) map[string]any {
	t.Helper()
	var env struct {
		Data map[string]any `json:"data"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &env); err != nil {
		t.Fatalf("body %q: %v", rec.Body.String(), err)
	}
	return env.Data
}

func TestKeysetNeedsTheAPIToken(t *testing.T) {
	h, _ := keysetRouter(t)
	for _, method := range []string{http.MethodGet, http.MethodPut} {
		for _, auth := range []string{"", "Bearer wrong"} {
			req := httptest.NewRequest(method, "/api/keyset", strings.NewReader(string(keysettest.Document(StateMigrating, 1))))
			req.Header.Set("If-Match", "0")
			if auth != "" {
				req.Header.Set("Authorization", auth)
			}
			rec := httptest.NewRecorder()
			h.ServeHTTP(rec, req)
			if rec.Code != http.StatusUnauthorized {
				t.Errorf("%s auth=%q: %d", method, auth, rec.Code)
			}
		}
	}
}

func TestKeysetGetAndCompareAndSwapPut(t *testing.T) {
	h, store := keysetRouter(t)

	// No keyset: the account is plaintext.
	rec := call(h, http.MethodGet, "", nil)
	if rec.Code != 200 || strings.TrimSpace(rec.Body.String()) != `{"data":null}` || rec.Header().Get("ETag") != `"0"` {
		t.Fatalf("empty GET: %d %s etag=%s", rec.Code, rec.Body.String(), rec.Header().Get("ETag"))
	}

	doc := keysettest.Document(StateMigrating, 1)
	// A blind write is refused: it could undo another device's rotation.
	if rec := call(h, http.MethodPut, string(doc), nil); rec.Code != http.StatusPreconditionRequired {
		t.Fatalf("PUT without If-Match: %d %s", rec.Code, rec.Body.String())
	}
	if rec := call(h, http.MethodPut, string(doc), map[string]string{"If-Match": "nope"}); rec.Code != http.StatusBadRequest {
		t.Fatalf("PUT bad If-Match: %d", rec.Code)
	}
	// Creating needs If-Match 0.
	if rec := call(h, http.MethodPut, string(doc), map[string]string{"If-Match": "1"}); rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "KEYSET_CONFLICT") {
		t.Fatalf("create with If-Match 1: %d %s", rec.Code, rec.Body.String())
	}
	if rec := call(h, http.MethodPut, `{"format":1}`, map[string]string{"If-Match": "0"}); rec.Code != http.StatusBadRequest {
		t.Fatalf("invalid keyset: %d %s", rec.Code, rec.Body.String())
	}

	// Unknown fields ride along untouched; the server owns `revision`.
	var withExtra map[string]any
	_ = json.Unmarshal(doc, &withExtra)
	withExtra["futureField"] = "kept"
	withExtra["revision"] = 41
	body, _ := json.Marshal(withExtra)
	rec = call(h, http.MethodPut, string(body), map[string]string{"If-Match": `"0"`})
	if rec.Code != 200 || rec.Header().Get("ETag") != `"1"` {
		t.Fatalf("create: %d %s", rec.Code, rec.Body.String())
	}
	got := dataOf(t, rec)
	if got["revision"].(float64) != 1 || got["futureField"] != "kept" || got["accountId"] != "B4VEN2" || got["state"] != StateMigrating {
		t.Fatalf("stored keyset: %v", got)
	}
	rec = call(h, http.MethodGet, "", nil)
	if rec.Header().Get("ETag") != `"1"` || dataOf(t, rec)["futureField"] != "kept" {
		t.Fatalf("GET after create: %s %s", rec.Header().Get("ETag"), rec.Body.String())
	}
	info, err := store.Info(t.Context())
	if err != nil || !info.Encrypting() || info.Strict() || info.Revision != 1 {
		t.Fatalf("info after create: %+v %v", info, err)
	}

	// A device holding revision 1 wins; one still holding 0 (or 1 again) loses.
	enc := keysettest.Document(StateEncrypted, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2})
	if rec := call(h, http.MethodPut, string(enc), map[string]string{"If-Match": "1"}); rec.Code != 200 || rec.Header().Get("ETag") != `"2"` {
		t.Fatalf("swap: %d %s", rec.Code, rec.Body.String())
	}
	for _, stale := range []string{"0", "1", "3"} {
		rec := call(h, http.MethodPut, string(doc), map[string]string{"If-Match": stale})
		if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), `"code":"KEYSET_CONFLICT"`) {
			t.Fatalf("stale If-Match %s: %d %s", stale, rec.Code, rec.Body.String())
		}
	}
	info, _ = store.Info(t.Context())
	if !info.Strict() || info.ActiveKid != 2 || !info.Kids[1] || info.Revision != 2 {
		t.Fatalf("lost swaps changed the keyset: %+v", info)
	}
}

// Two devices creating the first keyset at once: exactly one wins.
func TestKeysetConcurrentCreateHasOneWinner(t *testing.T) {
	h, _ := keysetRouter(t)
	doc := string(keysettest.Document(StateMigrating, 1))
	const n = 8
	codes := make([]int, n)
	var wg sync.WaitGroup
	for i := range n {
		wg.Add(1)
		go func() {
			defer wg.Done()
			codes[i] = call(h, http.MethodPut, doc, map[string]string{"If-Match": "0"}).Code
		}()
	}
	wg.Wait()
	wins := 0
	for _, c := range codes {
		switch c {
		case 200:
			wins++
		case http.StatusConflict:
		default:
			t.Fatalf("unexpected status %d", c)
		}
	}
	if wins != 1 {
		t.Fatalf("%d winners: %v", wins, codes)
	}
}

// The keyset state machine (plan §9): the only way out of "encrypted" is an
// explicitly confirmed move to "migrating", and "plaintext" is reachable from
// "migrating" only once no envelope is left on the server.
func TestKeysetStateMachine(t *testing.T) {
	h, store := keysetRouter(t)
	pool := store.pool
	rev := int64(0)
	put := func(state string, headers map[string]string) *httptest.ResponseRecorder {
		t.Helper()
		if headers == nil {
			headers = map[string]string{}
		}
		headers["If-Match"] = strconv.FormatInt(rev, 10)
		rec := call(h, http.MethodPut, string(keysettest.Document(state, 1)), headers)
		if rec.Code == 200 {
			rev++
		}
		return rec
	}
	expect := func(rec *httptest.ResponseRecorder, status int, code string) {
		t.Helper()
		if rec.Code != status || (code != "" && !strings.Contains(rec.Body.String(), `"code":"`+code+`"`)) {
			t.Fatalf("got %d %s, want %d %s", rec.Code, rec.Body.String(), status, code)
		}
	}

	expect(put(StateEncrypted, nil), 409, "KEYSET_TRANSITION") // no keyset → encrypted
	expect(put(StatePlaintext, nil), 200, "")
	expect(put(StateEncrypted, nil), 409, "KEYSET_TRANSITION") // plaintext → encrypted
	expect(put(StateMigrating, nil), 200, "")
	expect(put(StateEncrypted, nil), 200, "")
	expect(put(StateEncrypted, nil), 200, "")                  // rotations stay encrypted
	expect(put(StatePlaintext, nil), 409, "KEYSET_TRANSITION") // never straight back
	expect(put(StatePlaintext, map[string]string{RollbackHeader: "1"}), 409, "KEYSET_TRANSITION")
	expect(put(StateMigrating, nil), 409, "ROLLBACK_NOT_CONFIRMED")
	expect(put(StateMigrating, map[string]string{RollbackHeader: "yes"}), 409, "ROLLBACK_NOT_CONFIRMED")
	if info, _ := store.Info(t.Context()); !info.Strict() {
		t.Fatalf("refused transitions changed the state: %+v", info)
	}
	expect(put(StateMigrating, map[string]string{RollbackHeader: "1"}), 200, "")

	// migrating → plaintext waits for the last envelope, trash included.
	ctx := t.Context()
	if _, err := pool.Exec(ctx, `INSERT INTO notes (id, title, content, deleted_at) VALUES ('8a4ead30-46a2-4d3c-90e6-e0c292c5a376', 'plain', $1, NOW())`, keysettest.Envelope(1, 9)); err != nil {
		t.Fatal(err)
	}
	if _, err := pool.Exec(ctx, `INSERT INTO hnotes (id, title) VALUES ('00000000-0000-4000-8000-000000000001', $1)`, keysettest.Envelope(1, 9)); err != nil {
		t.Fatal(err)
	}
	expect(put(StatePlaintext, nil), 409, "ROLLBACK_INCOMPLETE")
	if _, err := pool.Exec(ctx, `UPDATE notes SET content = 'back to text'`); err != nil {
		t.Fatal(err)
	}
	expect(put(StatePlaintext, nil), 409, "ROLLBACK_INCOMPLETE")
	// Legacy text that only starts with "rv1:" doesn't block it.
	if _, err := pool.Exec(ctx, `UPDATE hnotes SET title = 'rv1: my old label'`); err != nil {
		t.Fatal(err)
	}
	expect(put(StatePlaintext, nil), 200, "")
	if info, _ := store.Info(ctx); info.Encrypting() {
		t.Fatalf("rollback did not end in plaintext: %+v", info)
	}
}
