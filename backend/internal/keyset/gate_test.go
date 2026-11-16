package keyset

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/shared"
)

func mustParse(t *testing.T, doc []byte) Info {
	t.Helper()
	info, err := parse(doc)
	if err != nil {
		t.Fatal(err)
	}
	return info
}

func TestParseReadsOnlyWhatTheServerNeeds(t *testing.T) {
	info := mustParse(t, keysettest.Document(StateEncrypted, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}))
	if !info.Exists || info.State != StateEncrypted || info.ActiveKid != 2 || info.MinClient != 1 || !info.Kids[1] || info.Kids[2] {
		t.Fatalf("parsed %+v", info)
	}
	// Unknown fields and unlock methods are a client matter.
	var doc map[string]any
	_ = json.Unmarshal(keysettest.Document(StatePlaintext, 1), &doc)
	doc["futureField"] = map[string]any{"x": 1}
	doc["unlock"].(map[string]any)["passkey"] = map[string]any{}
	raw, _ := json.Marshal(doc)
	if _, err := parse(raw); err != nil {
		t.Fatalf("unknown fields must be accepted: %v", err)
	}
}

func TestParseRejectsWhatTheServerCannotInterpret(t *testing.T) {
	mutate := func(f func(map[string]any)) []byte {
		var doc map[string]any
		_ = json.Unmarshal(keysettest.Document(StateMigrating, 1), &doc)
		f(doc)
		raw, _ := json.Marshal(doc)
		return raw
	}
	cases := map[string][]byte{
		"not json":         []byte("nope"),
		"array":            []byte("[]"),
		"null":             []byte("null"),
		"two objects":      append(keysettest.Document(StateMigrating, 1), keysettest.Document(StateMigrating, 1)...),
		"format 2":         mutate(func(d map[string]any) { d["format"] = 2 }),
		"format missing":   mutate(func(d map[string]any) { delete(d, "format") }),
		"bad state":        mutate(func(d map[string]any) { d["state"] = "done" }),
		"minClient 0":      mutate(func(d map[string]any) { d["minClient"] = 0 }),
		"minClient frac":   mutate(func(d map[string]any) { d["minClient"] = 1.5 }),
		"activeKid 0":      mutate(func(d map[string]any) { d["activeKid"] = 0 }),
		"activeKid absent": mutate(func(d map[string]any) { d["activeKid"] = 9 }),
		"no vault keys":    mutate(func(d map[string]any) { d["vaultKeys"] = []any{} }),
		"duplicate kid": mutate(func(d map[string]any) {
			vk := d["vaultKeys"].([]any)
			d["vaultKeys"] = append(vk, vk[0])
		}),
		"retired active": mutate(func(d map[string]any) {
			d["vaultKeys"].([]any)[0].(map[string]any)["retired"] = true
		}),
	}
	for name, body := range cases {
		if _, err := parse(body); err == nil {
			t.Errorf("%s: accepted", name)
		}
	}
}

func TestCheckFieldOnlyInStrictMode(t *testing.T) {
	plaintext := Info{}
	migrating := mustParse(t, keysettest.Document(StateMigrating, 1))
	encrypted := mustParse(t, keysettest.Document(StateEncrypted, 2, keysettest.Key{Kid: 1, Retired: true}, keysettest.Key{Kid: 2}))
	for _, info := range []Info{plaintext, migrating} {
		if err := info.CheckField("title", "plain"); err != nil {
			t.Fatalf("%s: plaintext refused: %v", info.State, err)
		}
		if err := info.CheckBlob([]byte("%PDF")); err != nil {
			t.Fatalf("%s: plain blob refused: %v", info.State, err)
		}
	}
	if err := encrypted.CheckField("title", keysettest.Envelope(2, 8)); err != nil {
		t.Fatalf("valid envelope refused: %v", err)
	}
	for name, value := range map[string]string{
		"plaintext":   "plain",
		"empty":       "",
		"malformed":   "rv1:abc",
		"unknown kid": keysettest.Envelope(7, 8),
		"retired kid": keysettest.Envelope(1, 8),
	} {
		err := encrypted.CheckField("title", value)
		var appErr *shared.AppError
		if !errors.As(err, &appErr) || appErr.Status != http.StatusUnprocessableEntity || appErr.Code != "ENCRYPTION_REQUIRED" {
			t.Errorf("%s: got %v", name, err)
		}
	}
	if err := encrypted.CheckBlob([]byte("%PDF")); err == nil {
		t.Fatal("plain blob accepted in strict mode")
	}
	if err := encrypted.CheckBlob([]byte("RVB1....")); err != nil {
		t.Fatal(err)
	}
}

// gateServer mounts Gate over a handler that records what got through.
func gateServer(info Info, loads *int) (http.Handler, *[]string) {
	var reached []string
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, _ := io.ReadAll(r.Body)
		reached = append(reached, r.Method+" "+r.URL.Path+" "+FromContext(r.Context()).State+" "+string(body))
		w.WriteHeader(http.StatusOK)
	})
	load := func(context.Context) (Info, error) {
		*loads++
		return info, nil
	}
	return Gate(load)(next), &reached
}

func do(h http.Handler, method, path, body string, headers map[string]string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(body))
	for k, v := range headers {
		req.Header.Set(k, v)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec
}

var syncRoutes = []struct{ method, path string }{
	{http.MethodGet, "/api/sync/pull"},
	{http.MethodPost, "/api/sync/push"},
	{http.MethodPut, "/api/sync/files/0b6c1f9e-2f7e-4c55-9f1f-0a1b2c3d4e5f/blob"},
	{http.MethodGet, "/api/hnotes"},
	{http.MethodGet, "/api/hnotes/sync/snapshot"},
	{http.MethodGet, "/api/hnotes/sync/pull"},
	{http.MethodPost, "/api/hnotes/sync/push"},
	{http.MethodGet, "/api/hnotes/h1/pages"},
	{http.MethodPut, "/api/hnotes/h1/pages/p1/blobs/drawing"},
	{http.MethodPut, "/api/hnotes/h1/pages/p1/blobs/images/i1"},
	{http.MethodGet, "/api/hnotes/h1/pages/p1/blobs/preview"},
}

// The 426 matrix: no keyset or state plaintext → nothing changes, header or
// not; migrating/encrypted → every sync/hnote route needs X-Raven-Crypto.
func TestGate426Matrix(t *testing.T) {
	states := []struct {
		name string
		info Info
		gate bool
	}{
		{"no keyset", Info{}, false},
		{"plaintext", mustParse(t, keysettest.Document(StatePlaintext, 1)), false},
		{"migrating", mustParse(t, keysettest.Document(StateMigrating, 1)), true},
		{"encrypted", mustParse(t, keysettest.Document(StateEncrypted, 1)), true},
	}
	for _, st := range states {
		for _, rt := range syncRoutes {
			for _, header := range []string{"", "1", "garbage", "0"} {
				loads := 0
				h, _ := gateServer(st.info, &loads)
				headers := map[string]string{}
				if header != "" {
					headers[CryptoHeader] = header
				}
				rec := do(h, rt.method, rt.path, "", headers)
				want := http.StatusOK
				if st.gate && header != "1" {
					want = http.StatusUpgradeRequired
				}
				if rec.Code != want {
					t.Errorf("%s %s %s header=%q: %d, want %d (%s)", st.name, rt.method, rt.path, header, rec.Code, want, rec.Body.String())
				}
				if want == http.StatusUpgradeRequired && !strings.Contains(rec.Body.String(), `"code":"CLIENT_TOO_OLD"`) {
					t.Errorf("426 body: %s", rec.Body.String())
				}
			}
		}
	}
}

func TestGateHonoursMinClient(t *testing.T) {
	var doc map[string]any
	_ = json.Unmarshal(keysettest.Document(StateEncrypted, 1), &doc)
	doc["minClient"] = 3
	raw, _ := json.Marshal(doc)
	info := mustParse(t, raw)
	loads := 0
	h, _ := gateServer(info, &loads)
	for header, want := range map[string]int{"1": 426, "2": 426, "3": 200, "4": 200} {
		if rec := do(h, http.MethodGet, "/api/sync/pull", "", map[string]string{CryptoHeader: header}); rec.Code != want {
			t.Errorf("X-Raven-Crypto %s: %d, want %d", header, rec.Code, want)
		}
	}
}

// Routes the gate can't affect never cost a keyset read, and /api/keyset is
// readable by an old client (that's how it learns it must update).
func TestGateLeavesOtherRoutesAlone(t *testing.T) {
	info := mustParse(t, keysettest.Document(StateEncrypted, 1))
	for _, rt := range []struct{ method, path string }{
		{http.MethodGet, "/api/keyset"},
		{http.MethodPut, "/api/keyset"},
		{http.MethodGet, "/api/notes"},
		{http.MethodGet, "/api/files/0b6c1f9e-2f7e-4c55-9f1f-0a1b2c3d4e5f/content"},
		{http.MethodGet, "/api/links"},
		{http.MethodGet, "/api/connections/google/callback"},
		{http.MethodGet, "/health"},
		{http.MethodOptions, "/api/sync/push"},
	} {
		loads := 0
		h, _ := gateServer(info, &loads)
		if rec := do(h, rt.method, rt.path, "", nil); rec.Code != http.StatusOK || loads != 0 {
			t.Errorf("%s %s: %d, %d keyset reads", rt.method, rt.path, rec.Code, loads)
		}
	}
}

func TestGateRefusesRESTContentWritesOnceEncrypting(t *testing.T) {
	writes := []struct{ method, path, body string }{
		{http.MethodPost, "/api/notes", `{"content":"x"}`},
		{http.MethodPatch, "/api/notes/n1", `{"content":"plain"}`},
		{http.MethodDelete, "/api/notes/n1", ""},
		{http.MethodDelete, "/api/files/f1", ""},
		{http.MethodPost, "/api/files", ""},
		{http.MethodPost, "/api/hnotes", `{"title":"x"}`},
		{http.MethodPost, "/api/hnotes/h1/import-pdf", ""},
		{http.MethodPut, "/api/hnotes/h1/pages/p1/drawing", ""},
		{http.MethodPost, "/api/hnotes/h1/pages/p1/images", ""},
		{http.MethodPost, "/api/hnotes/h1/pages", ""},
		{http.MethodPatch, "/api/hnotes/h1", `{"title":"plain"}`},
		{http.MethodPatch, "/api/hnotes/h1", `{"is_pinned":true,"title":"plain"}`},
		{http.MethodPatch, "/api/hnotes/h1", `not json`},
	}
	crypto := map[string]string{CryptoHeader: "1"}
	for _, st := range []string{StateMigrating, StateEncrypted} {
		info := mustParse(t, keysettest.Document(st, 1))
		for _, wr := range writes {
			loads := 0
			h, _ := gateServer(info, &loads)
			rec := do(h, wr.method, wr.path, wr.body, crypto)
			if rec.Code != http.StatusConflict || !strings.Contains(rec.Body.String(), `"code":"ENCRYPTED_VAULT"`) {
				t.Errorf("%s %s %s %s: %d %s", st, wr.method, wr.path, wr.body, rec.Code, rec.Body.String())
			}
		}
		// The bookmark PATCH every client makes still works, body intact.
		loads := 0
		h, reached := gateServer(info, &loads)
		if rec := do(h, http.MethodPatch, "/api/hnotes/h1", `{"is_pinned":true}`, crypto); rec.Code != http.StatusOK {
			t.Errorf("%s bookmark PATCH: %d", st, rec.Code)
		}
		if len(*reached) != 1 || !strings.HasSuffix((*reached)[0], `{"is_pinned":true}`) || !strings.Contains((*reached)[0], st) {
			t.Errorf("bookmark PATCH reached handler as %v", *reached)
		}
	}
	// Plaintext: every one of those writes goes through untouched.
	for _, info := range []Info{{}, mustParse(t, keysettest.Document(StatePlaintext, 1))} {
		for _, wr := range writes {
			loads := 0
			h, reached := gateServer(info, &loads)
			if rec := do(h, wr.method, wr.path, wr.body, nil); rec.Code != http.StatusOK {
				t.Errorf("plaintext %s %s: %d", wr.method, wr.path, rec.Code)
			}
			if len(*reached) != 1 || !strings.HasSuffix((*reached)[0], " "+wr.body) {
				t.Errorf("plaintext %s %s reached as %v", wr.method, wr.path, *reached)
			}
		}
	}
}

func TestGatePassesStateToHandlers(t *testing.T) {
	info := mustParse(t, keysettest.Document(StateEncrypted, 1))
	loads := 0
	h, reached := gateServer(info, &loads)
	do(h, http.MethodPut, "/api/sync/files/x/blob", "", map[string]string{CryptoHeader: "1"})
	if len(*reached) != 1 || !strings.Contains((*reached)[0], StateEncrypted) {
		t.Fatalf("context state: %v", *reached)
	}
}

func TestParseIfMatch(t *testing.T) {
	for raw, want := range map[string]int64{"0": 0, "7": 7, `"7"`: 7, `W/"12"`: 12, " 3 ": 3} {
		if got, ok := parseIfMatch(raw); !ok || got != want {
			t.Errorf("%q → %d %v", raw, got, ok)
		}
	}
	for _, raw := range []string{"*", "-1", "x", `"1.5"`, "9223372036854775807"} {
		if _, ok := parseIfMatch(raw); ok {
			t.Errorf("%q accepted", raw)
		}
	}
}
