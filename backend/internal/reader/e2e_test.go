package reader

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	"github.com/wabarurse/raven/internal/inknotes"
	"github.com/wabarurse/raven/internal/mcp"
	"github.com/wabarurse/raven/internal/server"
	"github.com/wabarurse/raven/internal/shared"
)

// The whole path on real services: a device uploads page pictures and pushes a notebook over the API, an agent reads it over /mcp.
// Needs TEST_DATABASE_URL (a superuser URL of a throwaway Postgres) and TEST_S3_ENDPOINT / TEST_S3_ACCESS_KEY / TEST_S3_SECRET_KEY (a throwaway MinIO).
type rig struct {
	t     *testing.T
	srv   *httptest.Server
	pool  *pgxpool.Pool
	store *shared.Storage
}

func newRig(t *testing.T) *rig {
	t.Helper()
	endpoint := os.Getenv("TEST_S3_ENDPOINT")
	if endpoint == "" {
		t.Skip("TEST_DATABASE_URL and TEST_S3_ENDPOINT are required for the end-to-end MCP check")
	}
	pool := testPool(t)
	bucket := fmt.Sprintf("mcp-e2e-%d", time.Now().UnixNano())
	store := shared.NewStorage(endpoint, endpoint, os.Getenv("TEST_S3_ACCESS_KEY"), os.Getenv("TEST_S3_SECRET_KEY"), bucket)
	if err := store.EnsureBucket(context.Background()); err != nil {
		t.Fatal(err)
	}
	repo := inknotes.NewRepository(pool)
	pictures := inknotes.NewPreviewStore(store, repo)
	api := []server.Mount{func(r chi.Router) {
		inknotes.NewHandler(inknotes.NewService(repo), store).WithPreviews(pictures).RegisterRoutes(r)
	}}
	door := mcp.New(mcp.Info{Name: "raven", Version: "test", Instructions: Instructions}, Tools(NewPgLibrary(pool), pictures))
	srv := httptest.NewServer(server.PrivateRouter(nil, api, door))
	t.Cleanup(srv.Close)
	return &rig{t: t, srv: srv, pool: pool, store: store}
}

func (r *rig) do(method, path string, body []byte) (int, []byte) {
	r.t.Helper()
	req, _ := http.NewRequest(method, r.srv.URL+path, bytes.NewReader(body))
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		r.t.Fatal(err)
	}
	defer resp.Body.Close()
	out, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, out
}

func (r *rig) call(tool, args string) result {
	r.t.Helper()
	code, out := r.do("POST", "/mcp", []byte(fmt.Sprintf(`{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":%q,"arguments":%s}}`, tool, args)))
	var reply struct{ Result result }
	if code != 200 || json.Unmarshal(out, &reply) != nil {
		r.t.Fatalf("%s %s: %d %s", tool, args, code, out)
	}
	return reply.Result
}

var page1, page2 = pageID(1), pageID(2)

func hash(c string) string { return strings.Repeat(c, 64) }

func (r *rig) push(base int64, edited time.Time, pages []inknotes.PageRef, deleted bool) int64 {
	r.t.Helper()
	nb := inknotes.Notebook{ID: bookID, Title: "Sketches", PageCount: len(pages), CoverTone: "dark", Pages: pages, CreatedAt: edited, EditedAt: edited, BaseRevision: base, Deleted: deleted}
	body, _ := json.Marshal(inknotes.PushRequest{Notebooks: []inknotes.Notebook{nb}})
	code, out := r.do("POST", "/api/inknotes/sync/push", body)
	var reply struct{ Data inknotes.PushResponse }
	if code != 200 || json.Unmarshal(out, &reply) != nil || reply.Data.Results[0].Status != inknotes.StatusApplied {
		r.t.Fatalf("push: %d %s", code, out)
	}
	return reply.Data.Results[0].Revision
}

func (r *rig) upload(page, h string, data []byte) {
	r.t.Helper()
	if code, out := r.do("PUT", "/api/inknotes/"+bookID+"/blobs/preview/"+page+"/"+h, data); code != 200 {
		r.t.Fatalf("upload: %d %s", code, out)
	}
}

// settles waits for the background pruning to leave n pictures.
func (r *rig) settles(n int) []string {
	r.t.Helper()
	var s []string
	for range 200 {
		if s = r.stored(); len(s) == n {
			return s
		}
		time.Sleep(25 * time.Millisecond)
	}
	r.t.Fatalf("want %d pictures stored, got %v", n, s)
	return nil
}

func (r *rig) stored() []string {
	objs, err := r.store.ListObjects(context.Background(), "inknotes/"+bookID+"/previews/")
	if err != nil {
		r.t.Fatal(err)
	}
	var out []string
	for _, o := range objs {
		out = append(out, strings.TrimPrefix(o.Key, "inknotes/"+bookID+"/previews/"))
	}
	return out
}

func TestAnAgentReadsWhatTheDeviceSynced(t *testing.T) {
	r := newRig(t)
	ctx := context.Background()
	if _, err := r.pool.Exec(ctx, `INSERT INTO notes (id, title, content) VALUES ($1, 'Garden plan', 'plant **tomatoes**')`, noteID); err != nil {
		t.Fatal(err)
	}
	at := time.Date(2027, 1, 2, 9, 0, 0, 0, time.UTC)
	rev := r.push(0, at, []inknotes.PageRef{{ID: page1, Hash: hash("a")}, {ID: page2, Hash: hash("b")}}, false)

	// The handshake a real client does, then the notes and the notebook by title.
	code, out := r.do("POST", "/mcp", []byte(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}`))
	if code != 200 || !strings.Contains(string(out), `"name":"raven"`) {
		t.Fatalf("initialize: %d %s", code, out)
	}
	if got := r.call("search", `{"query":"sket"}`).text(); !strings.Contains(got, "notebook "+bookID+` "Sketches"`) || strings.Contains(got, "Garden") {
		t.Errorf("search: %s", got)
	}
	if got := r.call("read_note", `{"id":"`+noteID+`"}`).text(); !strings.Contains(got, "plant **tomatoes**") {
		t.Errorf("read_note: %s", got)
	}

	// No picture yet: said in words, nothing breaks (an older app that sends none is like this forever).
	first := r.call("read_pages", `{"id":"`+bookID+`","pages":[1,2]}`)
	if first.IsError || len(first.Content) != 2 || !strings.Contains(first.text(), "no picture yet") {
		t.Fatalf("no pictures: %+v", first)
	}

	// A picture arrives, named by the page's hash.
	r.upload(page1, hash("a"), grayPNG(1200, 1600, 0x40))
	got := r.call("read_pages", `{"id":"`+bookID+`","pages":[1,2]}`)
	if len(got.Content) != 3 || got.Content[1].Type != "image" || !strings.Contains(got.text(), "picture matches the page's current ink") {
		t.Fatalf("current picture: %+v", got.text())
	}
	if data, _ := base64.StdEncoding.DecodeString(got.Content[1].Data); !bytes.Equal(data, grayPNG(1200, 1600, 0x40)) {
		t.Error("the image is not the uploaded picture")
	}

	// The page is drawn on: the same picture is now older than the ink, and says so.
	rev = r.push(rev, at.Add(time.Minute), []inknotes.PageRef{{ID: page1, Hash: hash("c")}, {ID: page2, Hash: hash("b")}}, false)
	if got := r.call("read_pages", `{"id":"`+bookID+`","pages":[1]}`).text(); !strings.Contains(got, "OLDER than the page's ink") {
		t.Errorf("stale picture: %s", got)
	}
	if got := r.call("read_notebook", `{"id":"`+bookID+`"}`).text(); !strings.Contains(got, "1 older than the page's ink") {
		t.Errorf("read_notebook: %s", got)
	}
	sheet := r.call("see_pages", `{"id":"`+bookID+`"}`)
	if len(sheet.Content) != 2 || !strings.Contains(sheet.text(), "orange border): 1") || !strings.Contains(sheet.text(), "crossed): 2") {
		t.Errorf("see_pages: %s", sheet.text())
	}

	// The new picture supersedes the old one, which the next push drops from the store.
	r.upload(page1, hash("c"), grayPNG(1200, 1600, 0x80))
	if len(r.stored()) != 2 {
		t.Fatalf("both pictures are stored until the next push: %v", r.stored())
	}
	rev = r.push(rev, at.Add(2*time.Minute), []inknotes.PageRef{{ID: page1, Hash: hash("c")}, {ID: page2, Hash: hash("b")}}, false)
	if s := r.settles(1); s[0] != page1+"/"+hash("c")+".png" {
		t.Errorf("superseded picture not dropped: %v", s)
	}
	if got := r.call("read_pages", `{"id":"`+bookID+`","pages":[1]}`).text(); !strings.Contains(got, "current ink") {
		t.Errorf("after the new picture: %s", got)
	}

	// Hostile input changes nothing in the database or the store.
	var before, after string
	snapshot := `SELECT (SELECT count(*) || max(updated_at)::text FROM notes) || (SELECT count(*) || max(sync_revision)::text FROM ink_notebooks)`
	r.pool.QueryRow(ctx, snapshot).Scan(&before)
	for _, c := range [][2]string{
		{"search", `{"query":"%"}`}, {"search", `{"query":"'; DELETE FROM notes; --"}`}, {"read_note", `{"id":"` + noteID + `' OR '1'='1"}`},
		{"read_notebook", `{"id":"` + strings.Repeat("f", 10000) + `"}`}, {"read_pages", `{"id":"` + bookID + `","pages":[99999999999999999999, "../x", {"a":1}]}`},
		{"see_pages", `{"id":"` + bookID + `","count":1000}`}, {"delete_note", `{"id":"` + noteID + `"}`},
	} {
		r.call(c[0], c[1])
	}
	for _, body := range []string{`{`, `[]`, `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":7}`, strings.Repeat("x", 100000)} {
		r.do("POST", "/mcp", []byte(body))
	}
	r.pool.QueryRow(ctx, snapshot).Scan(&after)
	if before != after || len(r.stored()) != 1 {
		t.Errorf("a read changed something:\n%s\n%s\n%v", before, after, r.stored())
	}

	// Deleted items are gone from every tool, and a notebook's delete removes its pictures.
	if _, err := r.pool.Exec(ctx, `UPDATE notes SET deleted_at = NOW() WHERE id = $1`, noteID); err != nil {
		t.Fatal(err)
	}
	if got := r.call("read_note", `{"id":"`+noteID+`"}`); !got.IsError || !strings.Contains(got.text(), "no note with id") {
		t.Errorf("a deleted note: %+v", got)
	}
	if got := r.call("search", `{"query":"garden"}`).text(); strings.Contains(got, noteID) {
		t.Errorf("a deleted note in search: %s", got)
	}
	r.push(rev, at.Add(3*time.Minute), nil, true)
	if got := r.call("read_notebook", `{"id":"`+bookID+`"}`); !got.IsError {
		t.Errorf("a deleted notebook: %+v", got)
	}
	if got := r.call("recent", `{}`).text(); strings.Contains(got, bookID) || strings.Contains(got, noteID) {
		t.Errorf("a deleted item in recent: %s", got)
	}
	r.settles(0)

	// A folder deleted with its contents takes the notebook's pictures along, though the push names only the folder.
	const folder = "33333333-3333-4333-8333-333333333333"
	folders := func(rev int64, extra string) {
		if code, out := r.do("POST", "/api/inknotes/sync/push", []byte(fmt.Sprintf(`{"folders":[{"id":%q,"name":"F","createdAt":%q,"editedAt":%q,"baseRevision":%d%s}]}`,
			folder, at.Format(time.RFC3339), at.Add(time.Duration(rev)*time.Hour).Format(time.RFC3339), rev, extra))); code != 200 {
			t.Fatalf("folder push: %d %s", code, out)
		}
	}
	folders(0, "")
	r.push(0, at.Add(time.Hour), []inknotes.PageRef{{ID: page1, Hash: hash("a")}}, false)
	r.upload(page1, hash("a"), grayPNG(10, 10, 0))
	if _, err := r.pool.Exec(ctx, `UPDATE ink_notebooks SET folder_id = $1 WHERE id = $2`, folder, bookID); err != nil {
		t.Fatal(err)
	}
	folders(1, `,"deleted":true,"deleteContents":true`)
	r.settles(0)
}
