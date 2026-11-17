package shared

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
)

// authRouter mirrors cmd/api/main.go's shape: /health and the share pages at
// the root, everything else under /api, the token middleware on the router.
func authRouter(token string) http.Handler {
	r := chi.NewRouter()
	r.Use(RequireAPIToken(token))
	ok := func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusOK) }
	r.Get("/health", ok)
	r.Get("/share/note/{id}", ok)
	r.Get("/share/graph", ok)
	r.Route("/api", func(api chi.Router) {
		api.Get("/sync/pull", ok)
		api.Post("/sync/push", ok)
		api.Get("/hnotes", ok)
		api.Get("/files", ok)
		api.Get("/files/{id}", ok)
		api.Get("/files/{id}/content", ok)
		api.Get("/files/{id}/thumbnail", ok)
		api.Get("/connections/google/callback", ok)
		api.Get("/connections/google/start", ok)
	})
	return r
}

func status(t *testing.T, h http.Handler, method, path, auth string) int {
	t.Helper()
	req := httptest.NewRequest(method, path, strings.NewReader(""))
	if auth != "" {
		req.Header.Set("Authorization", auth)
	}
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	return rec.Code
}

const fileID = "0b4c9e1a-7f2d-4c3b-9a8e-1f2e3d4c5b6a"

func TestRequireAPIToken_UnsetKeepsEverythingOpen(t *testing.T) {
	h := authRouter("")
	for _, path := range []string{"/health", "/api/sync/pull", "/api/hnotes", "/api/files", "/share/note/x"} {
		if got := status(t, h, http.MethodGet, path, ""); got != http.StatusOK {
			t.Errorf("%s without token (auth disabled): got %d, want 200", path, got)
		}
	}
	if got := status(t, h, http.MethodPost, "/api/sync/push", ""); got != http.StatusOK {
		t.Errorf("POST /api/sync/push (auth disabled): got %d, want 200", got)
	}
}

func TestRequireAPIToken_SetRejectsMissingAndWrong(t *testing.T) {
	h := authRouter("s3cret")
	for _, path := range []string{"/api/sync/pull", "/api/hnotes", "/api/files", "/api/files/" + fileID, "/api/connections/google/start"} {
		if got := status(t, h, http.MethodGet, path, ""); got != http.StatusUnauthorized {
			t.Errorf("%s without header: got %d, want 401", path, got)
		}
		if got := status(t, h, http.MethodGet, path, "Bearer wrong"); got != http.StatusUnauthorized {
			t.Errorf("%s wrong token: got %d, want 401", path, got)
		}
		if got := status(t, h, http.MethodGet, path, "Bearer s3cret-but-longer"); got != http.StatusUnauthorized {
			t.Errorf("%s token with suffix: got %d, want 401", path, got)
		}
		if got := status(t, h, http.MethodGet, path, "Basic s3cret"); got != http.StatusUnauthorized {
			t.Errorf("%s non-bearer scheme: got %d, want 401", path, got)
		}
	}
	if got := status(t, h, http.MethodPost, "/api/sync/push", ""); got != http.StatusUnauthorized {
		t.Errorf("POST /api/sync/push without header: got %d, want 401", got)
	}
}

func TestRequireAPIToken_401Body(t *testing.T) {
	req := httptest.NewRequest(http.MethodGet, "/api/sync/pull", nil)
	rec := httptest.NewRecorder()
	authRouter("s3cret").ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("got %d, want 401", rec.Code)
	}
	if ct := rec.Header().Get("Content-Type"); ct != "application/json" {
		t.Errorf("Content-Type = %q, want application/json", ct)
	}
	if !strings.Contains(rec.Body.String(), `"code":"UNAUTHORIZED"`) {
		t.Errorf("body = %s, want UNAUTHORIZED code", rec.Body.String())
	}
	if rec.Header().Get("WWW-Authenticate") == "" {
		t.Error("missing WWW-Authenticate header")
	}
}

func TestRequireAPIToken_SetAcceptsRightToken(t *testing.T) {
	h := authRouter("s3cret")
	for _, auth := range []string{"Bearer s3cret", "bearer s3cret", "Bearer  s3cret"} {
		if got := status(t, h, http.MethodGet, "/api/sync/pull", auth); got != http.StatusOK {
			t.Errorf("GET /api/sync/pull with %q: got %d, want 200", auth, got)
		}
	}
	if got := status(t, h, http.MethodPost, "/api/sync/push", "Bearer s3cret"); got != http.StatusOK {
		t.Errorf("POST /api/sync/push with token: got %d, want 200", got)
	}
}

func TestRequireAPIToken_PublicRoutesStayOpen(t *testing.T) {
	h := authRouter("s3cret")
	public := []string{
		"/health",
		"/share/note/" + fileID,
		"/share/graph",
		"/api/connections/google/callback?code=x&state=y",
		"/api/files/" + fileID + "/content",
		"/api/files/" + fileID + "/thumbnail",
	}
	for _, path := range public {
		if got := status(t, h, http.MethodGet, path, ""); got != http.StatusOK {
			t.Errorf("%s without token: got %d, want 200 (public)", path, got)
		}
	}
	// A CORS preflight never carries the header and must reach the CORS layer.
	if got := status(t, h, http.MethodOptions, "/api/sync/pull", ""); got == http.StatusUnauthorized {
		t.Error("OPTIONS /api/sync/pull was rejected with 401")
	}
}

func TestIsPublicAPIPath(t *testing.T) {
	cases := []struct {
		method, path string
		want         bool
	}{
		{http.MethodGet, "/api/files/" + fileID + "/content", true},
		{http.MethodGet, "/api/files/" + fileID + "/thumbnail", true},
		{http.MethodGet, "/api/files/" + fileID, false},
		{http.MethodGet, "/api/files", false},
		{http.MethodPost, "/api/files", false},
		{http.MethodGet, "/api/files/not-a-uuid/content", false},
		{http.MethodGet, "/api/files/" + fileID + "/content/../../sync/pull", false},
		{http.MethodGet, "/api/connections/google/callback", true},
		{http.MethodGet, "/api/connections/google/start", false},
		{http.MethodGet, "/api/hnotes/" + fileID + "/preview", false},
		{http.MethodGet, "/api/sync/pull", false},
	}
	for _, c := range cases {
		if got := IsPublicAPIPath(c.method, c.path); got != c.want {
			t.Errorf("IsPublicAPIPath(%s %s) = %v, want %v", c.method, c.path, got, c.want)
		}
	}
}
