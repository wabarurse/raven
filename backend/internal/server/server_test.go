package server

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/files"
	"github.com/wabarurse/raven/internal/notes"
	"github.com/wabarurse/raven/internal/share"
	"github.com/wabarurse/raven/internal/shared"
)

const (
	publicNote  = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
	privateNote = "bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb"
	deletedNote = "cccccccc-cccc-cccc-cccc-cccccccccccc"
	publicFile  = "11111111-1111-1111-1111-111111111111"
	privateFile = "22222222-2222-2222-2222-222222222222"
	token       = "s3cret"
)

// fakeNotes is the note store: deleted notes are simply not returned, as the
// real repository filters deleted_at.
type fakeNotes struct{ all []notes.Note }

func (f fakeNotes) GetByID(_ context.Context, id string) (notes.Note, error) {
	for _, n := range f.all {
		if n.ID == id {
			return n, nil
		}
	}
	return notes.Note{}, shared.NotFound("note " + id + " not found")
}

func (f fakeNotes) List(context.Context) ([]notes.Note, error) { return f.all, nil }

// fakeFiles serves two files; only publicFile is referenced by a public note.
type fakeFiles struct{ files.Service }

func (fakeFiles) ContentBytes(_ context.Context, id string) ([]byte, string, error) {
	return []byte("open " + id), "image/png", nil
}

func (fakeFiles) PublicContentBytes(_ context.Context, id string) ([]byte, string, error) {
	if id != publicFile {
		return nil, "", shared.NotFound("file not found")
	}
	return []byte("public " + id), "image/png", nil
}

func (fakeFiles) PublicThumbnailBytes(_ context.Context, id string) ([]byte, error) {
	if id != publicFile {
		return nil, shared.NotFound("file not found")
	}
	return []byte("thumb"), nil
}

// apiStub stands in for the /api handlers (notes, sync, …): all that matters is
// that the routes exist on the private door and not on the public one.
func apiStub(r chi.Router) {
	ok := func(w http.ResponseWriter, _ *http.Request) { _, _ = w.Write([]byte("api ok")) }
	r.Get("/notes", ok)
	r.Get("/sync/pull", ok)
	r.Post("/sync/push", ok)
	r.Get("/hnotes", ok)
}

func doors(tok string) (public, private http.Handler) {
	reader := fakeNotes{all: []notes.Note{
		{ID: publicNote, Title: "Shared", Content: "hello ![pic](file:" + publicFile + ")", IsPublic: true},
		{ID: privateNote, Title: "Private", Content: "secret", IsPublic: false},
	}}
	f := files.NewHandler(fakeFiles{})
	g := share.NewHandler(share.NewService(reader, "https://pub.example"))
	// The same wiring as cmd/api/main.go.
	pub := []Mount{g.RegisterRoutes, f.RegisterPublicRoutes}
	api := []Mount{apiStub, f.RegisterRoutes}
	return PublicRouter(pub...), PrivateRouter(tok, pub, api)
}

func do(h http.Handler, method, path, auth string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(method, path, strings.NewReader(""))
	if auth != "" {
		req.Header.Set("Authorization", auth)
	}
	res := httptest.NewRecorder()
	h.ServeHTTP(res, req)
	return res
}

func TestPublicDoorHasNoAPI(t *testing.T) {
	public, _ := doors("")
	for _, c := range []struct{ method, path string }{
		{"GET", "/api/notes"},
		{"GET", "/api/sync/pull"},
		{"POST", "/api/sync/push"},
		{"GET", "/api/hnotes"},
		{"GET", "/api/files"},
		{"GET", "/api/files/" + publicFile + "/content"},
		{"GET", "/api/files/" + publicFile + "/thumbnail"},
		{"GET", "/api/inknotes/sync/snapshot"},
		{"GET", "/api"},
	} {
		// 404, not 401: a token (or none) changes nothing, the route is not there.
		for _, auth := range []string{"", "Bearer " + token} {
			if got := do(public, c.method, c.path, auth).Code; got != http.StatusNotFound {
				t.Errorf("%s %s (auth %q): status = %d, want 404", c.method, c.path, auth, got)
			}
		}
	}
}

func TestPublicDoorServesHealthAndASharedNote(t *testing.T) {
	public, _ := doors("")
	if got := do(public, "GET", "/health", "").Code; got != http.StatusOK {
		t.Errorf("/health = %d", got)
	}
	res := do(public, "GET", "/"+publicNote, "")
	if res.Code != http.StatusOK || !strings.Contains(res.Body.String(), "<title>Shared</title>") {
		t.Fatalf("shared note: %d %s", res.Code, res.Body.String())
	}
	// The page points at the public attachment path, never at /api.
	body := res.Body.String()
	if !strings.Contains(body, `src="https://pub.example/files/`+publicFile+`/content"`) {
		t.Errorf("the page does not point at the public attachment route:\n%s", body)
	}
	if strings.Contains(body, "/api/") {
		t.Errorf("the page links to /api:\n%s", body)
	}
	if got := do(public, "GET", "/share/graph", "").Code; got != http.StatusOK {
		t.Errorf("/share/graph = %d", got)
	}
}

func TestPrivateDeletedAndMissingNotesAreTheSame404(t *testing.T) {
	public, _ := doors("")
	private := do(public, "GET", "/"+privateNote, "")
	deleted := do(public, "GET", "/"+deletedNote, "")
	missing := do(public, "GET", "/11111111-0000-0000-0000-000000000000", "")
	for name, res := range map[string]*httptest.ResponseRecorder{"private": private, "deleted": deleted, "missing": missing} {
		if res.Code != http.StatusNotFound {
			t.Errorf("%s: status = %d, want 404", name, res.Code)
		}
		if res.Body.String() != private.Body.String() {
			t.Errorf("%s answers differently from private:\n%s", name, res.Body.String())
		}
	}
	if strings.Contains(private.Body.String(), "secret") || strings.Contains(private.Body.String(), "Private") {
		t.Errorf("the 404 leaks the private note:\n%s", private.Body.String())
	}
}

func TestOldShareLinkRedirects(t *testing.T) {
	public, _ := doors("")
	res := do(public, "GET", "/share/note/"+publicNote, "")
	if res.Code != http.StatusMovedPermanently || res.Header().Get("Location") != "/"+publicNote {
		t.Fatalf("got %d Location %q, want 301 to /%s", res.Code, res.Header().Get("Location"), publicNote)
	}
}

func TestPublicAttachmentAllowedOnlyForPublicNotes(t *testing.T) {
	public, _ := doors("")
	for _, kind := range []string{"content", "thumbnail"} {
		if got := do(public, "GET", "/files/"+publicFile+"/"+kind, "").Code; got != http.StatusOK {
			t.Errorf("public file %s = %d, want 200", kind, got)
		}
		if got := do(public, "GET", "/files/"+privateFile+"/"+kind, "").Code; got != http.StatusNotFound {
			t.Errorf("non-public file %s = %d, want 404", kind, got)
		}
	}
	// No list, no metadata, no upload on the public door.
	for _, path := range []string{"/files", "/files/" + publicFile} {
		if got := do(public, "GET", path, "").Code; got == http.StatusOK {
			t.Errorf("GET %s answered 200 on the public door", path)
		}
	}
}

func TestPrivateDoorIsTheFullAPI(t *testing.T) {
	_, private := doors("")
	for _, c := range []struct{ method, path string }{
		{"GET", "/health"},
		{"GET", "/api/notes"},
		{"GET", "/api/sync/pull"},
		{"POST", "/api/sync/push"},
		{"GET", "/api/hnotes"},
		{"GET", "/api/files/" + privateFile + "/content"},
		{"GET", "/" + publicNote},
	} {
		if got := do(private, c.method, c.path, "").Code; got != http.StatusOK {
			t.Errorf("%s %s = %d, want 200 (no token configured)", c.method, c.path, got)
		}
	}
}

func TestPrivateDoorStillEnforcesTheTokenWhenSet(t *testing.T) {
	_, private := doors(token)
	if got := do(private, "GET", "/api/notes", "").Code; got != http.StatusUnauthorized {
		t.Errorf("no token = %d, want 401", got)
	}
	if got := do(private, "GET", "/api/notes", "Bearer nope").Code; got != http.StatusUnauthorized {
		t.Errorf("wrong token = %d, want 401", got)
	}
	if got := do(private, "GET", "/api/notes", "Bearer "+token).Code; got != http.StatusOK {
		t.Errorf("right token = %d, want 200", got)
	}
	// Unchanged exemptions: health, share pages, file content.
	for _, path := range []string{"/health", "/" + publicNote, "/api/files/" + privateFile + "/content"} {
		if got := do(private, "GET", path, "").Code; got != http.StatusOK {
			t.Errorf("%s = %d, want 200 without a token", path, got)
		}
	}
}

// Path and method tricks on the public door: encoded slashes, doubled or dotted
// segments, case, trailing slashes and every method. None may reach an /api
// handler (their stub answers "api ok"), the private files route ("open …") or
// CORS, and each is a plain 404 (never 401, never 405).
func TestPublicDoorPathAndMethodTricksAre404(t *testing.T) {
	public, _ := doors(token)
	paths := []string{
		"/api", "/api/", "/api/notes", "/api/notes/", "/API/notes", "/api%2Fnotes", "/api%2fnotes",
		"//api/notes", "/./api/notes", "/x/../api/notes", "/api/./notes", "/api//notes", "/%61pi/notes",
		"/api/files/" + privateFile + "/content", "/files/" + privateFile + "/content",
		"/files/" + privateFile + "%2Fcontent", "/FILES/" + publicFile + "/content", "/files/" + publicFile + "/content/",
		"/" + publicNote + "/", "/" + privateNote, "/share/graph/" + privateNote,
	}
	for _, method := range []string{"GET", "HEAD", "POST", "PUT", "PATCH", "DELETE", "OPTIONS"} {
		for _, path := range paths {
			req := httptest.NewRequest(method, path, strings.NewReader(""))
			req.Header.Set("Origin", "https://elsewhere.example")
			req.Header.Set("Access-Control-Request-Method", "GET")
			req.Header.Set("Authorization", "Bearer "+token)
			res := httptest.NewRecorder()
			public.ServeHTTP(res, req)
			body := res.Body.String()
			if res.Code != http.StatusNotFound {
				t.Errorf("%s %s = %d, want 404", method, path, res.Code)
			}
			if strings.Contains(body, "api ok") || strings.Contains(body, "open ") || strings.Contains(body, "secret") {
				t.Errorf("%s %s leaked: %q", method, path, body)
			}
			if res.Header().Get("Access-Control-Allow-Origin") != "" {
				t.Errorf("%s %s sent CORS headers on the public door", method, path)
			}
		}
	}
}
