package files

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

const (
	publicFileID  = "11111111-1111-1111-1111-111111111111"
	privateFileID = "22222222-2222-2222-2222-222222222222"
)

// fakeRepo knows two files; only publicFileID is referenced by a public note.
type fakeRepo struct{ Repository }

func (fakeRepo) GetByID(_ context.Context, id string) (FileRow, error) {
	thumb := "files/" + id + "/thumbnail.png"
	switch id {
	case publicFileID, privateFileID:
		return FileRow{ID: id, StorageKey: "files/" + id + "/original.png", ThumbnailKey: &thumb, MimeType: "image/png"}, nil
	}
	return FileRow{}, shared.NotFound("file " + id + " not found")
}

func (fakeRepo) IsReferencedByPublicNote(_ context.Context, id string) (bool, error) {
	return id == publicFileID, nil
}

type fakeStorage struct{ Storage }

func (fakeStorage) GetObject(_ context.Context, key string) ([]byte, string, error) {
	return []byte("bytes of " + key), "image/png", nil
}

func publicRouter() chi.Router {
	r := chi.NewRouter()
	NewHandler(NewService(fakeRepo{}, fakeStorage{}, "https://tailnet.example")).RegisterPublicRoutes(r)
	return r
}

func get(h http.Handler, path string) *httptest.ResponseRecorder {
	res := httptest.NewRecorder()
	h.ServeHTTP(res, httptest.NewRequest(http.MethodGet, path, nil))
	return res
}

func TestPublicDoorServesAFilePublicNotesReference(t *testing.T) {
	for _, kind := range []string{"content", "thumbnail"} {
		res := get(publicRouter(), "/files/"+publicFileID+"/"+kind)
		if res.Code != http.StatusOK {
			t.Fatalf("%s: status = %d, want 200", kind, res.Code)
		}
		if !strings.Contains(res.Body.String(), "bytes of files/"+publicFileID) {
			t.Fatalf("%s: unexpected body %q", kind, res.Body.String())
		}
	}
}

func TestPublicDoorHidesEveryOtherFileTheSameWay(t *testing.T) {
	missing := "33333333-3333-3333-3333-333333333333"
	for _, kind := range []string{"content", "thumbnail"} {
		// Unreferenced (or only in private notes), malformed and unknown ids all
		// answer like a file that does not exist.
		for _, id := range []string{privateFileID, missing, "abc", "1", strings.ToUpper(privateFileID)} {
			res := get(publicRouter(), "/files/"+id+"/"+kind)
			if res.Code != http.StatusNotFound {
				t.Errorf("%s %q: status = %d, want 404", kind, id, res.Code)
			}
			if len(id) == 36 && strings.Contains(res.Body.String(), id) {
				t.Errorf("%s %q: the 404 echoes the id: %s", kind, id, res.Body.String())
			}
		}
	}
}

func TestPublicDoorHasNoListOrMetadataRoutes(t *testing.T) {
	for _, path := range []string{"/files", "/files/" + publicFileID, "/api/files", "/api/files/" + publicFileID + "/content"} {
		if got := get(publicRouter(), path).Code; got != http.StatusNotFound {
			t.Errorf("%s: status = %d, want 404", path, got)
		}
	}
}

type errRepo struct{ fakeRepo }

func (errRepo) IsReferencedByPublicNote(context.Context, string) (bool, error) {
	return false, errors.New("db down")
}

func TestPublicDoorFailsClosedWhenTheLookupFails(t *testing.T) {
	r := chi.NewRouter()
	NewHandler(NewService(errRepo{}, fakeStorage{}, "")).RegisterPublicRoutes(r)
	if got := get(r, "/files/"+publicFileID+"/content").Code; got == http.StatusOK {
		t.Fatalf("status = %d, a failed lookup must not serve the file", got)
	}
}
