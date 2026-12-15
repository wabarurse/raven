package inknotes

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/aws/aws-sdk-go-v2/service/s3/types"
	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

type memoryStorage struct{ objects map[string][]byte }

func (m *memoryStorage) PutObject(ctx context.Context, key string, data []byte, contentType string) error {
	m.objects[key] = data
	return nil
}

func (m *memoryStorage) GetObject(ctx context.Context, key string) ([]byte, string, error) {
	if d, ok := m.objects[key]; ok {
		return d, "application/octet-stream", nil
	}
	return nil, "", &types.NoSuchKey{}
}

// server mounts the routes exactly as main.go does: under /api, behind the bearer token.
func server(t *testing.T) (*httptest.Server, *memoryStorage) {
	t.Helper()
	store := &memoryStorage{objects: map[string][]byte{}}
	r := chi.NewRouter()
	r.Use(shared.RequireAPIToken("secret"))
	r.Route("/api", func(api chi.Router) { NewHandler(NewService(newMemoryRepo()), store).RegisterRoutes(api) })
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return srv, store
}

func do(t *testing.T, srv *httptest.Server, method, path, token string, body []byte) (*http.Response, []byte) {
	t.Helper()
	req, _ := http.NewRequest(method, srv.URL+path, bytes.NewReader(body))
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	var buf bytes.Buffer
	buf.ReadFrom(resp.Body)
	return resp, buf.Bytes()
}

func TestEveryRouteNeedsTheToken(t *testing.T) {
	srv, _ := server(t)
	page := "11111111-2222-4333-8444-555555555555"
	routes := []struct{ method, path string }{
		{"POST", "/api/inknotes/sync/push"},
		{"GET", "/api/inknotes/sync/pull"},
		{"GET", "/api/inknotes/sync/snapshot"},
		{"PUT", "/api/inknotes/" + id + "/blobs/manifest/" + xHash},
		{"GET", "/api/inknotes/" + id + "/blobs/manifest/" + xHash},
		{"PUT", "/api/inknotes/" + id + "/blobs/page/" + page + "/" + xHash},
		{"GET", "/api/inknotes/" + id + "/blobs/page/" + page + "/" + xHash},
		{"PUT", "/api/inknotes/" + id + "/blobs/asset/" + xHash},
		{"GET", "/api/inknotes/" + id + "/blobs/asset/" + xHash},
		{"PUT", "/api/inknotes/" + id + "/blobs/cover"},
		{"GET", "/api/inknotes/" + id + "/blobs/cover"},
	}
	for _, rt := range routes {
		for _, token := range []string{"", "wrong"} {
			resp, _ := do(t, srv, rt.method, rt.path, token, []byte("x"))
			if resp.StatusCode != http.StatusUnauthorized {
				t.Errorf("%s %s with token %q: %d, want 401", rt.method, rt.path, token, resp.StatusCode)
			}
		}
	}
}

func sha(data string) string {
	sum := sha256.Sum256([]byte(data))
	return hex.EncodeToString(sum[:])
}

// xHash is the SHA-256 of "x", the body the token test sends.
var xHash = sha("x")

func TestBlobRoundTripAndValidation(t *testing.T) {
	srv, store := server(t)
	path := "/api/inknotes/" + id + "/blobs/manifest/" + sha("RINM-bytes")
	if resp, _ := do(t, srv, "PUT", path, "secret", []byte("RINM-bytes")); resp.StatusCode != 200 {
		t.Fatalf("put: %d", resp.StatusCode)
	}
	if string(store.objects["inknotes/"+id+"/manifests/"+sha("RINM-bytes")+".rinkm"]) != "RINM-bytes" {
		t.Fatalf("stored at %v", store.objects)
	}
	if resp, body := do(t, srv, "GET", path, "secret", nil); resp.StatusCode != 200 || string(body) != "RINM-bytes" {
		t.Fatalf("get: %d %q", resp.StatusCode, body)
	}
	if resp, _ := do(t, srv, "GET", "/api/inknotes/"+id+"/blobs/cover", "secret", nil); resp.StatusCode != 404 {
		t.Fatalf("a missing blob is a 404, got %d", resp.StatusCode)
	}
	if resp, _ := do(t, srv, "PUT", path, "secret", nil); resp.StatusCode != 400 {
		t.Fatalf("an empty body is a 400, got %d", resp.StatusCode)
	}
	page := "11111111-2222-4333-8444-555555555555"
	for _, bad := range []string{
		"/api/inknotes/" + id + "/blobs/page/..%2F..%2Fx/" + xHash, "/api/inknotes/" + id + "/blobs/page/" + page, "/api/inknotes/" + id + "/blobs/asset/xyz",
		"/api/inknotes/" + id + "/blobs/zzz", "/api/inknotes/" + id + "/blobs/manifest", "/api/inknotes/not-a-uuid/blobs/manifest/" + xHash,
		// The bytes must be what the name says: a different version never lands under another's name.
		"/api/inknotes/" + id + "/blobs/manifest/" + sha("other"), "/api/inknotes/" + id + "/blobs/page/" + page + "/" + sha("other"),
		"/api/inknotes/" + id + "/blobs/asset/" + sha("other"),
	} {
		if resp, _ := do(t, srv, "PUT", bad, "secret", []byte("x")); resp.StatusCode < 400 || resp.StatusCode >= 500 {
			t.Errorf("%s must be a 4xx, got %d", bad, resp.StatusCode)
		}
	}
	if len(store.objects) != 1 {
		t.Fatalf("nothing but the manifest may be stored: %v", store.objects)
	}
	pagePath := "/api/inknotes/" + id + "/blobs/page/" + page + "/" + xHash
	if resp, _ := do(t, srv, "PUT", pagePath, "secret", []byte("x")); resp.StatusCode != 200 {
		t.Fatalf("page put: %d", resp.StatusCode)
	}
	if resp, body := do(t, srv, "GET", pagePath, "secret", nil); resp.StatusCode != 200 || string(body) != "x" {
		t.Fatalf("page get: %d %q", resp.StatusCode, body)
	}
}

func TestPushThenPullOverHTTP(t *testing.T) {
	srv, _ := server(t)
	n := notebook(0, t0)
	n.Title = "over http"
	body, _ := json.Marshal(PushRequest{Notebooks: []Notebook{n}})
	resp, out := do(t, srv, "POST", "/api/inknotes/sync/push", "secret", body)
	if resp.StatusCode != 200 || !strings.Contains(string(out), `"status":"applied"`) {
		t.Fatalf("push: %d %s", resp.StatusCode, out)
	}
	resp, out = do(t, srv, "GET", "/api/inknotes/sync/pull?since=0", "secret", nil)
	if resp.StatusCode != 200 || !strings.Contains(string(out), "over http") {
		t.Fatalf("pull: %d %s", resp.StatusCode, out)
	}
	if resp, _ := do(t, srv, "GET", "/api/inknotes/sync/pull?since=abc", "secret", nil); resp.StatusCode != 400 {
		t.Fatalf("a bad cursor is a 400, got %d", resp.StatusCode)
	}
	if resp, _ := do(t, srv, "POST", "/api/inknotes/sync/push", "secret", []byte("{")); resp.StatusCode != 400 {
		t.Fatalf("bad JSON is a 400, got %d", resp.StatusCode)
	}
}
