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

// Review should-fix 6: shape validation, succession rules and the
// append-only history.
func TestKeysetShapeSuccessionAndHistory(t *testing.T) {
	h, store := keysetRouter(t)
	mutate := func(state string, f func(map[string]any), keys ...keysettest.Key) string {
		var doc map[string]any
		_ = json.Unmarshal(keysettest.Document(state, maxKid(keys), keys...), &doc)
		if f != nil {
			f(doc)
		}
		raw, _ := json.Marshal(doc)
		return string(raw)
	}
	for name, body := range map[string]string{
		"bad account id": mutate(StateMigrating, func(d map[string]any) { d["accountId"] = "B4VEI2" }, keysettest.Key{Kid: 1}),
		"no unlock":      mutate(StateMigrating, func(d map[string]any) { delete(d, "unlock") }, keysettest.Key{Kid: 1}),
		"low iterations": mutate(StateMigrating, func(d map[string]any) {
			d["unlock"].(map[string]any)["2skd"].(map[string]any)["kdf"].(map[string]any)["iterations"] = 1000
		}, keysettest.Key{Kid: 1}),
		"short salt": mutate(StateMigrating, func(d map[string]any) {
			d["unlock"].(map[string]any)["2skd"].(map[string]any)["kdf"].(map[string]any)["salt"] = "AAAA"
		}, keysettest.Key{Kid: 1}),
		"garbage wrap": mutate(StateMigrating, func(d map[string]any) {
			d["vaultKeys"].([]any)[0].(map[string]any)["wrapped"] = map[string]any{"2skd": "garbage"}
		}, keysettest.Key{Kid: 1}),
		"no createdAt": mutate(StateMigrating, func(d map[string]any) { delete(d["vaultKeys"].([]any)[0].(map[string]any), "createdAt") }, keysettest.Key{Kid: 1}),
	} {
		if rec := call(h, http.MethodPut, body, map[string]string{"If-Match": "0"}); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: %d %s", name, rec.Code, rec.Body.String())
		}
	}
	// A future kdf name is the client's business.
	future := mutate(StateMigrating, func(d map[string]any) {
		d["unlock"].(map[string]any)["2skd"].(map[string]any)["kdf"] = map[string]any{"alg": "argon2id", "m": 65536}
	}, keysettest.Key{Kid: 1})
	if rec := call(h, http.MethodPut, future, map[string]string{"If-Match": "0"}); rec.Code != 200 {
		t.Fatalf("future kdf: %d %s", rec.Code, rec.Body.String())
	}
	put := func(body string, rev int) *httptest.ResponseRecorder {
		return call(h, http.MethodPut, body, map[string]string{"If-Match": strconv.Itoa(rev)})
	}
	if rec := put(mutate(StateMigrating, nil, keysettest.Key{Kid: 1}), 1); rec.Code != 200 {
		t.Fatalf("rewrap: %d %s", rec.Code, rec.Body.String())
	}
	// Re-key: kid 1 retired, kid 2 active (SPEC §5.7.2).
	rekeyed := mutate(StateMigrating, nil, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2})
	if rec := put(rekeyed, 2); rec.Code != 200 {
		t.Fatalf("rekey: %d %s", rec.Code, rec.Body.String())
	}
	for name, body := range map[string]string{
		"other account":   mutate(StateMigrating, func(d map[string]any) { d["accountId"] = "ZZZZZZ" }, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}),
		"activeKid down":  mutate(StateMigrating, func(d map[string]any) { d["activeKid"] = 1 }, keysettest.Key{Kid: 1}, keysettest.Key{Kid: 2, Retired: true}),
		"drop active kid": mutate(StateMigrating, nil, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 3}),
		"un-retire":       mutate(StateMigrating, func(d map[string]any) { d["activeKid"] = 2 }, keysettest.Key{Kid: 1}, keysettest.Key{Kid: 2}),
	} {
		if rec := put(body, 3); rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), "KEYSET_SUCCESSION") {
			t.Errorf("%s: %d %s", name, rec.Code, rec.Body.String())
		}
	}
	// Drop retired (SPEC §5.7.4): kid 1 may go now.
	if rec := put(mutate(StateMigrating, nil, keysettest.Key{Kid: 2}), 3); rec.Code != 200 {
		t.Fatalf("drop retired: %d %s", rec.Code, rec.Body.String())
	}
	// Every stored revision is in the history, in order.
	rows, err := store.pool.Query(t.Context(), `SELECT revision, body FROM keyset_history ORDER BY revision`)
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	var revs []int64
	var last string
	for rows.Next() {
		var r int64
		if err := rows.Scan(&r, &last); err != nil {
			t.Fatal(err)
		}
		revs = append(revs, r)
	}
	current, _, _, _ := store.Get(t.Context())
	if len(revs) != 4 || revs[0] != 1 || revs[3] != 4 || last != string(current) {
		t.Fatalf("history: %v, last matches current: %v", revs, last == string(current))
	}
}

func maxKid(keys []keysettest.Key) int {
	m := 1
	for _, k := range keys {
		if !k.Retired && k.Kid > m {
			m = k.Kid
		}
	}
	return m
}

// Re-review low 3: a keyset row deleted by hand (history kept, as the restore
// notes say) doesn't break the next first PUT: the counter continues after the
// newest history revision, and the history stays intact.
func TestFirstPutAfterHandDeletedKeyset(t *testing.T) {
	h, store := keysetRouter(t)
	doc := string(keysettest.Document(StateMigrating, 1))
	for rev := range 3 {
		if rec := call(h, http.MethodPut, doc, map[string]string{"If-Match": strconv.Itoa(rev)}); rec.Code != 200 {
			t.Fatalf("put %d: %d %s", rev, rec.Code, rec.Body.String())
		}
	}
	if _, err := store.pool.Exec(t.Context(), `DELETE FROM keyset`); err != nil {
		t.Fatal(err)
	}
	if rec := call(h, http.MethodGet, "", nil); rec.Header().Get("ETag") != `"0"` {
		t.Fatalf("after delete: %s", rec.Body.String())
	}
	rec := call(h, http.MethodPut, doc, map[string]string{"If-Match": "0"})
	if rec.Code != 200 || rec.Header().Get("ETag") != `"4"` || dataOf(t, rec)["revision"].(float64) != 4 {
		t.Fatalf("first put after a hand delete: %d %s etag=%s", rec.Code, rec.Body.String(), rec.Header().Get("ETag"))
	}
	if rec := call(h, http.MethodPut, doc, map[string]string{"If-Match": "4"}); rec.Code != 200 {
		t.Fatalf("next put: %d %s", rec.Code, rec.Body.String())
	}
	var n int
	if err := store.pool.QueryRow(t.Context(), `SELECT COUNT(*) FROM keyset_history`).Scan(&n); err != nil || n != 5 {
		t.Fatalf("history rows %d %v", n, err)
	}
}
