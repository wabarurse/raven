package inknotes

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"net/http/httptest"
	"sort"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// previewStorage is the object store with listing and deleting; every write is one second later than the one before.
type previewStorage struct {
	memoryStorage
	modified map[string]time.Time
	clock    time.Time
}

func newPreviewStorage() *previewStorage {
	return &previewStorage{memoryStorage: memoryStorage{objects: map[string][]byte{}}, modified: map[string]time.Time{}, clock: t0}
}

func (s *previewStorage) PutObject(ctx context.Context, key string, data []byte, contentType string) error {
	s.clock = s.clock.Add(time.Second)
	s.modified[key] = s.clock
	return s.memoryStorage.PutObject(ctx, key, data, contentType)
}

func (s *previewStorage) ListObjects(_ context.Context, prefix string) ([]shared.Object, error) {
	var out []shared.Object
	for key, data := range s.objects {
		if strings.HasPrefix(key, prefix) {
			out = append(out, shared.Object{Key: key, Size: int64(len(data)), Modified: s.modified[key]})
		}
	}
	return out, nil
}

func (s *previewStorage) DeleteObject(_ context.Context, key string) error {
	delete(s.objects, key)
	return nil
}

func (s *previewStorage) keys(t *testing.T) []string {
	var out []string
	for k := range s.objects {
		out = append(out, strings.TrimPrefix(k, "inknotes/"))
	}
	sort.Strings(out)
	return out
}

func picture(w, h int) []byte {
	var b bytes.Buffer
	_ = png.Encode(&b, image.NewGray(image.Rect(0, 0, w, h)))
	return b.Bytes()
}

func previewServer(t *testing.T) (*httptest.Server, *previewStorage) {
	t.Helper()
	store := newPreviewStorage()
	r := chi.NewRouter()
	r.Route("/api", func(api chi.Router) {
		NewHandler(NewService(newMemoryRepo()), store).WithPreviews(NewPreviewStore(store)).RegisterRoutes(api)
	})
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return srv, store
}

const (
	pageA = "aaaaaaaa-0000-4000-8000-000000000001"
	pageB = "aaaaaaaa-0000-4000-8000-000000000002"
)

func h(c string) string { return strings.Repeat(c, 64) }

func previewPath(notebook, page, hash string) string {
	return "/api/inknotes/" + notebook + "/blobs/preview/" + page + "/" + hash
}

func TestPreviewUpload(t *testing.T) {
	srv, store := previewServer(t)
	padded := append(picture(10, 10), make([]byte, PreviewMaxBytes)...)
	truncated := picture(300, 300)[:100]
	cases := []struct {
		name, path string
		body       []byte
		status     int
	}{
		{"a PNG", previewPath(id, pageA, h("a")), picture(1200, 1600), 200},
		{"the same again (the name is the version)", previewPath(id, pageA, h("a")), picture(1200, 1600), 200},
		{"a PNG at the size limit", previewPath(id, pageB, h("a")), picture(2000, 2000), 200},
		{"upper case names are the same picture", previewPath(strings.ToUpper(id), strings.ToUpper(pageB), h("b")), picture(10, 10), 200},
		{"empty", previewPath(id, pageA, h("b")), nil, 400},
		{"not a PNG", previewPath(id, pageA, h("b")), []byte("GIF89a"), 400},
		{"a PNG cut short", previewPath(id, pageA, h("b")), truncated, 400},
		{"2001 px wide", previewPath(id, pageA, h("b")), picture(2001, 10), 400},
		{"2001 px high", previewPath(id, pageA, h("b")), picture(10, 2001), 400},
		{"over 3 MB", previewPath(id, pageA, h("b")), padded, 400},
		{"a page that is not a UUID", previewPath(id, "not-a-uuid", h("b")), picture(10, 10), 400},
		{"a hash that is not a SHA-256", previewPath(id, pageA, "abc"), picture(10, 10), 400},
		{"a notebook that is not a UUID", previewPath("nope", pageA, h("b")), picture(10, 10), 400},
	}
	for _, c := range cases {
		if resp, body := do(t, srv, "PUT", c.path, c.body); resp.StatusCode != c.status {
			t.Errorf("%s: %d %s, want %d", c.name, resp.StatusCode, body, c.status)
		}
	}
	want := []string{id + "/previews/" + pageA + "/" + h("a") + ".png", id + "/previews/" + pageB + "/" + h("a") + ".png", id + "/previews/" + pageB + "/" + h("b") + ".png"}
	if got := store.keys(t); strings.Join(got, " ") != strings.Join(want, " ") {
		t.Errorf("stored %v, want %v", got, want)
	}
	resp, body := do(t, srv, "GET", previewPath(id, pageA, h("a")), nil)
	if resp.StatusCode != 200 || resp.Header.Get("Content-Type") != "image/png" || !bytes.Equal(body, picture(1200, 1600)) {
		t.Errorf("get: %d %s", resp.StatusCode, resp.Header.Get("Content-Type"))
	}
	if resp, _ := do(t, srv, "GET", previewPath(id, pageA, h("c")), nil); resp.StatusCode != 404 {
		t.Errorf("a picture that is not there is a 404, got %d", resp.StatusCode)
	}
	_, body = do(t, srv, "GET", "/api/inknotes/"+id+"/previews", nil)
	var list struct{ Data []Preview }
	if err := json.Unmarshal(body, &list); err != nil || len(list.Data) != 3 {
		t.Errorf("list: %v %s", err, body)
	}
	if resp, _ := do(t, srv, "GET", "/api/inknotes/nope/previews", nil); resp.StatusCode != 400 {
		t.Errorf("list of a bad id: %d", resp.StatusCode)
	}
}

func TestPreviewsOffWithoutTheStore(t *testing.T) {
	srv, _ := server(t) // NewHandler without WithPreviews: what an older wiring does
	if resp, _ := do(t, srv, "PUT", previewPath(id, pageA, h("a")), picture(10, 10)); resp.StatusCode != 404 {
		t.Errorf("put: %d, want 404", resp.StatusCode)
	}
	if resp, _ := do(t, srv, "GET", "/api/inknotes/"+id+"/previews", nil); resp.StatusCode != 404 {
		t.Errorf("list: %d, want 404", resp.StatusCode)
	}
}

// Pruning: the current picture of a page is the only one kept; with none the newest stays; pictures of pages that are gone go; a deleted notebook loses all.
func TestPrune(t *testing.T) {
	pageC := "aaaaaaaa-0000-4000-8000-000000000003"
	other := "22222222-2222-4222-8222-222222222222"
	put := func(s *PreviewStore, notebook, page, hash string) {
		if _, err := s.Put(context.Background(), notebook, page, hash, picture(5, 5)); err != nil {
			t.Fatal(err)
		}
	}
	cases := []struct {
		name  string
		pages []PageRef
		want  []string
	}{
		{"current wins, the rest goes", []PageRef{{ID: pageA, Hash: h("b")}, {ID: pageB, Hash: h("c")}, {ID: pageC, Hash: h("a")}},
			[]string{pageA + "/" + h("b"), pageB + "/" + h("b"), pageC + "/" + h("a")}},
		{"no current picture: the newest stays", []PageRef{{ID: pageA, Hash: h("f")}, {ID: pageB, Hash: h("f")}, {ID: pageC, Hash: h("f")}},
			[]string{pageA + "/" + h("c"), pageB + "/" + h("b"), pageC + "/" + h("a")}},
		{"a page that left the notebook loses its pictures", []PageRef{{ID: pageB, Hash: h("b")}}, []string{pageB + "/" + h("b")}},
		{"a deleted notebook loses all", nil, nil},
	}
	for _, c := range cases {
		store := newPreviewStorage()
		s := NewPreviewStore(store)
		// Written oldest first: page A a, b, c; page B a, b; page C a.
		for _, v := range []struct{ page, hash string }{{pageA, h("a")}, {pageA, h("b")}, {pageA, h("c")}, {pageB, h("a")}, {pageB, h("b")}, {pageC, h("a")}} {
			put(s, id, v.page, v.hash)
		}
		put(s, other, pageA, h("a"))
		if err := s.Prune(context.Background(), id, c.pages); err != nil {
			t.Fatal(err)
		}
		var want []string
		for _, w := range c.want {
			want = append(want, id+"/previews/"+w+".png")
		}
		want = append(want, other+"/previews/"+pageA+"/"+h("a")+".png") // another notebook is never touched
		sort.Strings(want)
		if got := store.keys(t); strings.Join(got, "\n") != strings.Join(want, "\n") {
			t.Errorf("%s:\n got %v\nwant %v", c.name, got, want)
		}
	}
}

// A push prunes what it made useless, only when it was applied; a delete removes every picture; the notebook's other blobs stay.
func TestPushPrunesPictures(t *testing.T) {
	srv, store := previewServer(t)
	upload := func(page, hash string) {
		t.Helper()
		if resp, body := do(t, srv, "PUT", previewPath(id, page, hash), picture(20, 20)); resp.StatusCode != 200 {
			t.Fatalf("upload: %d %s", resp.StatusCode, body)
		}
	}
	push := func(n Notebook) PushResult {
		t.Helper()
		body, _ := json.Marshal(PushRequest{Notebooks: []Notebook{n}})
		resp, out := do(t, srv, "POST", "/api/inknotes/sync/push", body)
		var parsed struct{ Data PushResponse }
		if err := json.Unmarshal(out, &parsed); err != nil || resp.StatusCode != 200 || len(parsed.Data.Results) != 1 {
			t.Fatalf("push: %d %s", resp.StatusCode, out)
		}
		return parsed.Data.Results[0]
	}
	book := func(base int64, edited time.Time, hashA string) Notebook {
		n := notebook(base, edited)
		n.Pages = []PageRef{{ID: pageA, Hash: hashA}, {ID: pageB, Hash: h("b")}}
		return n
	}
	upload(pageA, h("a"))
	upload(pageB, h("b"))
	upload(pageB, h("c")) // ahead of the push that will name it, or left over
	first := push(book(0, t0, h("a")))
	if got := len(store.keys(t)); got != 2 {
		t.Fatalf("after the first push (page B's hash b is current, c is not): %v", store.keys(t))
	}
	// Page A changes: its old picture stays (older) until the new one has arrived, then it goes at the next push.
	second := push(book(first.Revision, t0.Add(time.Minute), h("d")))
	if got := store.keys(t); len(got) != 2 || !strings.Contains(strings.Join(got, " "), pageA+"/"+h("a")) {
		t.Fatalf("an older picture is kept until a newer one exists: %v", got)
	}
	upload(pageA, h("d"))
	third := push(book(second.Revision, t0.Add(2*time.Minute), h("d")))
	if got := store.keys(t); len(got) != 2 || strings.Contains(strings.Join(got, " "), h("a")) {
		t.Fatalf("the superseded picture is dropped: %v", got)
	}
	// A rejected push (an older edit from a device that has not seen the server's row) changes nothing.
	upload(pageA, h("e"))
	if res := push(book(first.Revision, t0, h("e"))); res.Status != StatusRejected {
		t.Fatalf("want a rejected push, got %+v", res)
	}
	if !strings.Contains(strings.Join(store.keys(t), " "), pageA+"/"+h("e")) {
		t.Fatalf("a rejected push must not prune: %v", store.keys(t))
	}
	// Other blobs are untouched by pruning; a delete takes every picture of the notebook.
	do(t, srv, "PUT", "/api/inknotes/"+id+"/blobs/manifest/"+sha("m"), []byte("m"))
	del := notebook(third.Revision, t0.Add(3*time.Minute))
	del.Deleted = true
	push(del)
	if got := store.keys(t); len(got) != 1 || !strings.Contains(got[0], "manifests/") {
		t.Fatalf("a delete removes the pictures and only them: %v", got)
	}
}
