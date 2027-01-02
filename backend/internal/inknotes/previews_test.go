package inknotes

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"image"
	"image/png"
	"net/http/httptest"
	"sort"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/shared"
)

// previewStorage is the object store with listing and deleting; every write is one second later than the one before. It fails the test when
// anything but a picture is deleted.
type previewStorage struct {
	t  *testing.T
	mu sync.Mutex
	memoryStorage
	modified map[string]time.Time
	clock    time.Time
	onList   func() error // runs after the listing was taken, before it is returned
}

func newPreviewStorage(t *testing.T) *previewStorage {
	return &previewStorage{t: t, memoryStorage: memoryStorage{objects: map[string][]byte{}}, modified: map[string]time.Time{}, clock: t0}
}

func (s *previewStorage) PutObject(ctx context.Context, key string, data []byte, contentType string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.clock = s.clock.Add(time.Second)
	s.modified[key] = s.clock
	return s.memoryStorage.PutObject(ctx, key, data, contentType)
}

func (s *previewStorage) GetObject(ctx context.Context, key string) ([]byte, string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.memoryStorage.GetObject(ctx, key)
}

func (s *previewStorage) ListObjects(_ context.Context, prefix string) ([]shared.Object, error) {
	s.mu.Lock()
	var out []shared.Object
	for key, data := range s.objects {
		if strings.HasPrefix(key, prefix) {
			out = append(out, shared.Object{Key: key, Size: int64(len(data)), Modified: s.modified[key]})
		}
	}
	hook := s.onList
	s.mu.Unlock()
	if hook != nil {
		return out, hook()
	}
	return out, nil
}

func (s *previewStorage) DeleteObject(_ context.Context, key string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if !strings.Contains(key, "/previews/") {
		s.t.Errorf("deleted %s, which is not a picture", key)
	}
	delete(s.objects, key)
	return nil
}

func (s *previewStorage) setOnList(f func() error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.onList = f
}

func (s *previewStorage) keys() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	var out []string
	for k := range s.objects {
		out = append(out, strings.TrimPrefix(k, "inknotes/"))
	}
	sort.Strings(out)
	return out
}

// The memory repository as a PageSource.
func (m *memoryRepo) LivePages(_ context.Context, id string) ([]PageRef, bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	row := m.rows[strings.ToLower(id)]
	if row == nil || row.Deleted {
		return nil, false, nil
	}
	return row.Pages, true, nil
}

func (m *memoryRepo) RecentlyDeleted(context.Context) ([]string, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []string
	for id, row := range m.rows {
		if row.Deleted {
			out = append(out, id)
		}
	}
	return out, nil
}

func picture(w, h int) []byte {
	var b bytes.Buffer
	_ = png.Encode(&b, image.NewGray(image.Rect(0, 0, w, h)))
	return b.Bytes()
}

// previewRig is a device talking to the API.
type previewRig struct {
	t     *testing.T
	srv   *httptest.Server
	store *previewStorage
}

func newPreviewRig(t *testing.T) *previewRig {
	t.Helper()
	store, repo := newPreviewStorage(t), newMemoryRepo()
	r := chi.NewRouter()
	r.Route("/api", func(api chi.Router) {
		NewHandler(NewService(repo), store).WithPreviews(NewPreviewStore(store, repo)).RegisterRoutes(api)
	})
	srv := httptest.NewServer(r)
	t.Cleanup(srv.Close)
	return &previewRig{t: t, srv: srv, store: store}
}

func (r *previewRig) push(n Notebook) PushResult {
	r.t.Helper()
	body, _ := json.Marshal(PushRequest{Notebooks: []Notebook{n}})
	resp, out := do(r.t, r.srv, "POST", "/api/inknotes/sync/push", body)
	var parsed struct{ Data PushResponse }
	if err := json.Unmarshal(out, &parsed); err != nil || resp.StatusCode != 200 || len(parsed.Data.Results) != 1 {
		r.t.Fatalf("push: %d %s", resp.StatusCode, out)
	}
	return parsed.Data.Results[0]
}

func (r *previewRig) upload(page, hash string) int {
	r.t.Helper()
	resp, _ := do(r.t, r.srv, "PUT", previewPath(id, page, hash), picture(20, 20))
	return resp.StatusCode
}

// settles waits until the store holds exactly these pictures of the notebook (pruning runs in the background).
func (r *previewRig) settles(why string, want ...string) {
	r.t.Helper()
	for i, w := range want {
		want[i] = id + "/previews/" + w + ".png"
	}
	sort.Strings(want)
	var got []string
	for deadline := time.Now().Add(5 * time.Second); time.Now().Before(deadline); time.Sleep(5 * time.Millisecond) {
		got = nil
		for _, k := range r.store.keys() {
			if strings.Contains(k, "/previews/") {
				got = append(got, k)
			}
		}
		if strings.Join(got, " ") == strings.Join(want, " ") {
			return
		}
	}
	r.t.Fatalf("%s:\n got %v\nwant %v", why, got, want)
}

const (
	pageA = "aaaaaaaa-0000-4000-8000-000000000001"
	pageB = "aaaaaaaa-0000-4000-8000-000000000002"
)

func h(c string) string { return strings.Repeat(c, 64) }

func previewPath(notebook, page, hash string) string {
	return "/api/inknotes/" + notebook + "/blobs/preview/" + page + "/" + hash
}

func version(base int64, edited time.Time, hashA string) Notebook {
	n := notebook(base, edited)
	n.Pages = []PageRef{{ID: pageA, Hash: hashA}, {ID: pageB, Hash: h("b")}}
	return n
}

func TestPreviewUpload(t *testing.T) {
	r := newPreviewRig(t)
	srv, store := r.srv, r.store
	r.push(notebook(0, t0))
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
		{"a notebook the server does not have", previewPath("22222222-2222-4222-8222-222222222222", pageA, h("b")), picture(10, 10), 404},
		{"a notebook that is not a UUID", previewPath("nope", pageA, h("b")), picture(10, 10), 400},
	}
	for _, c := range cases {
		if resp, body := do(t, srv, "PUT", c.path, c.body); resp.StatusCode != c.status {
			t.Errorf("%s: %d %s, want %d", c.name, resp.StatusCode, body, c.status)
		}
	}
	want := []string{id + "/previews/" + pageA + "/" + h("a") + ".png", id + "/previews/" + pageB + "/" + h("a") + ".png", id + "/previews/" + pageB + "/" + h("b") + ".png"}
	if got := store.keys(); strings.Join(got, " ") != strings.Join(want, " ") {
		t.Errorf("stored %v, want %v", got, want)
	}
	resp, body := do(t, srv, "GET", previewPath(id, pageA, h("a")), nil)
	if resp.StatusCode != 200 || resp.Header.Get("Content-Type") != "image/png" || !bytes.Equal(body, picture(1200, 1600)) {
		t.Errorf("get: %d %s", resp.StatusCode, resp.Header.Get("Content-Type"))
	}
	if resp, _ := do(t, srv, "GET", previewPath(id, pageA, h("c")), nil); resp.StatusCode != 404 {
		t.Errorf("a picture that is not there is a 404, got %d", resp.StatusCode)
	}
	_, body = do(t, srv, "GET", "/api/inknotes/"+strings.ToUpper(id)+"/previews", nil)
	var list struct{ Data []Preview }
	if err := json.Unmarshal(body, &list); err != nil || len(list.Data) != 3 {
		t.Errorf("list: %v %s", err, body)
	}
	if resp, _ := do(t, srv, "GET", "/api/inknotes/nope/previews", nil); resp.StatusCode != 400 {
		t.Errorf("list of a bad id: %d", resp.StatusCode)
	}
}

// The life of a notebook's pictures, as a device lives it: a superseded picture goes, the newest older one stays while there is no newer, a page
// that left loses its own, a rejected push changes nothing, a delete takes them all and only them, and a restored notebook starts again.
func TestPicturesFollowThePushes(t *testing.T) {
	r := newPreviewRig(t)
	do(t, r.srv, "PUT", "/api/inknotes/"+id+"/blobs/manifest/"+sha("m"), []byte("m"))
	rev := r.push(version(0, t0, h("a"))).Revision
	r.upload(pageA, h("a"))
	r.upload(pageB, h("b"))
	rev = r.push(version(rev, t0.Add(1*time.Minute), h("c"))).Revision
	r.upload(pageA, h("c"))
	stale := rev
	rev = r.push(version(rev, t0.Add(2*time.Minute), h("d"))).Revision
	r.settles("page A has no picture of d yet: its newest older one (c) stays, a goes", pageA+"/"+h("c"), pageB+"/"+h("b"))
	if res := r.push(version(stale, t0, h("e"))); res.Status != StatusRejected {
		t.Fatalf("want a rejected push, got %+v", res)
	}
	gone := notebook(rev, t0.Add(3*time.Minute))
	gone.Pages = []PageRef{{ID: pageB, Hash: h("b")}}
	rev = r.push(gone).Revision
	r.settles("page A left the notebook", pageB+"/"+h("b"))

	del := notebook(rev, t0.Add(4*time.Minute))
	del.Deleted = true
	rev = r.push(del).Revision
	r.settles("a delete takes every picture")
	if got := r.store.keys(); len(got) != 1 || !strings.Contains(got[0], "/manifests/") {
		t.Fatalf("a delete removes the pictures and only them: %v", got)
	}
	if code := r.upload(pageA, h("d")); code != 404 {
		t.Errorf("a picture that arrives after the delete: %d, want 404", code)
	}
	r.settles("a picture that arrives after the delete leaves nothing behind")

	r.push(version(rev, t0.Add(5*time.Minute), h("d")))
	if code := r.upload(pageA, h("d")); code != 200 {
		t.Errorf("a restored notebook takes pictures again: %d", code)
	}
	r.settles("restored", pageA+"/"+h("d"))
}

// Another device's push lands while the pictures are being pruned: what it needs stays, because the row is read after the listing.
func TestPruneDuringAnotherDevicesPush(t *testing.T) {
	store, repo := newPreviewStorage(t), newMemoryRepo()
	s, ctx := NewPreviewStore(store, repo), context.Background()
	repo.rows[id] = &Stored{Notebook: version(0, t0, h("a"))}
	for _, hash := range []string{h("a"), h("c")} {
		if _, err := s.Put(ctx, id, pageA, hash, picture(5, 5)); err != nil {
			t.Fatal(err)
		}
	}
	store.setOnList(func() error {
		repo.mu.Lock()
		defer repo.mu.Unlock()
		repo.rows[id] = &Stored{Notebook: version(0, t0, h("c"))}
		return nil
	})
	if err := s.Prune(ctx, id); err != nil {
		t.Fatal(err)
	}
	if got := store.keys(); len(got) != 1 || !strings.Contains(got[0], h("c")) {
		t.Errorf("the picture of the page's current ink must stay: %v", got)
	}
}

// The object store hangs or fails while pruning: the push answers at once all the same, and a later push cleans up.
func TestABrokenStoreNeverDelaysOrFailsAPush(t *testing.T) {
	r := newPreviewRig(t)
	rev := r.push(version(0, t0, h("a"))).Revision
	r.upload(pageA, h("a"))
	r.upload(pageA, h("c"))
	release := make(chan struct{})
	r.store.setOnList(func() error { <-release; return errors.New("store down") })
	started := time.Now()
	rev = r.push(version(rev, t0.Add(time.Minute), h("c"))).Revision
	if took := time.Since(started); took > 2*time.Second {
		t.Errorf("the push waited %v for the clean-up", took)
	}
	r.settles("nothing is dropped while the store is down", pageA+"/"+h("a"), pageA+"/"+h("c"))
	r.store.setOnList(nil)
	close(release)
	r.push(version(rev, t0.Add(2*time.Minute), h("c")))
	r.settles("the next push cleans up", pageA+"/"+h("c"))
}
