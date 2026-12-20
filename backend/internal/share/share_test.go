package share

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/go-chi/chi/v5"
	"github.com/wabarurse/raven/internal/notes"
	"github.com/wabarurse/raven/internal/shared"
)

const testBase = "https://twozero.example"

func render(t *testing.T, md string, others ...Document) string {
	t.Helper()
	docs := append([]Document{{ID: "note-1", Title: "Subject", Content: md}}, others...)
	return (&renderer{idx: newIndex(docs), base: testBase}).render(md, "note-1", []string{"note-1"})
}

func contains(t *testing.T, got, want string) {
	t.Helper()
	if !strings.Contains(got, want) {
		t.Errorf("missing %q in:\n%s", want, got)
	}
}

func TestRenderBlocks(t *testing.T) {
	cases := []struct{ name, md, want string }{
		{"heading", "## Plans", "<h2>Plans</h2>"},
		{"paragraph keeps line breaks", "hello1\nhello2", "<p>hello1<br />hello2</p>"},
		{"bullet list", "- one\n- two", "<ul><li>one</li><li>two</li></ul>"},
		{"ordered list", "1. one\n2. two", "<ol><li>one</li><li>two</li></ol>"},
		{"unchecked task", "- [ ] ship it", `<input type="checkbox" disabled /> ship it`},
		{"checked task", "- [x] shipped", `<input type="checkbox" disabled checked /> shipped`},
		{"blockquote", "> quoted", "<blockquote>quoted</blockquote>"},
		{"rule", "---\n", "<hr />"},
		{"callout", "> [!note] Heads up\n> body", `<aside class="callout"><strong>Heads up</strong>`},
		{"fenced code is not formatted", "```\n**raw**\n```", "<pre><code>**raw**</code></pre>"},
		{"inline code is not formatted", "a `**raw**` b", "<code>**raw**</code>"},
		{"footnote definition", "[^1]: the note", `<p class="footnote" id="fn-1">`},
		{"display math keeps the formula", "$$\nx^2\n$$", `<pre class="math"><code>x^2</code></pre>`},
		{"comments are dropped", "before %%hidden%% after", "before  after"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) { contains(t, render(t, c.md), c.want) })
	}
}

func TestRenderInline(t *testing.T) {
	cases := []struct{ name, md, want string }{
		{"bold", "**loud**", "<strong>loud</strong>"},
		{"italic", "*soft*", "<em>soft</em>"},
		{"underscore italic", "a _soft_ b", "a <em>soft</em> b"},
		{"strikethrough", "~~gone~~", "<del>gone</del>"},
		{"highlight", "==lit==", "<mark>lit</mark>"},
		{"link", "[docs](https://example.com)", `<a href="https://example.com">docs</a>`},
		{"footnote reference", "text[^1]", `<sup><a href="#fn-1">1</a></sup>`},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) { contains(t, render(t, c.md), c.want) })
	}
}

func TestRenderEscapesHTML(t *testing.T) {
	got := render(t, "<script>alert(1)</script>")
	if strings.Contains(got, "<script>") {
		t.Fatalf("raw markup survived escaping:\n%s", got)
	}
	contains(t, got, "&lt;script&gt;")
}

func TestRenderTable(t *testing.T) {
	got := render(t, "| a | b |\n| --- | ---: |\n| 1 | 2 |")
	contains(t, got, `<th style="text-align:left">a</th>`)
	contains(t, got, `<td style="text-align:right">2</td>`)
}

func TestAttachmentsResolveToTheStableProxy(t *testing.T) {
	contains(t, render(t, "![diagram](file:abc123)"),
		`<img alt="diagram" src="`+testBase+`/files/abc123/content" />`)
	contains(t, render(t, "[[file:abc123|Report.png]]"),
		`<a class="note-attachment" href="`+testBase+`/files/abc123/content">Report.png</a>`)
	// A PDF cannot be rasterised server-side, so it degrades to a link.
	contains(t, render(t, `![📄 Report.pdf](file:abc123 "open:file:abc123")`),
		`<a class="note-attachment" href="`+testBase+`/files/abc123/content">`)
}

func TestEmbedSizeSuffix(t *testing.T) {
	contains(t, render(t, "![cat|640x480](file:abc123)"), `alt="cat"`)
	contains(t, render(t, "![cat|640x480](file:abc123)"), `width="640" height="480"`)
}

func TestWikilinkPointsAtTheTargetSharePage(t *testing.T) {
	other := Document{ID: "note-2", Title: "Other", Content: "body"}
	contains(t, render(t, "see [[Other]]", other), `<a class="note-reference" href="/note-2">Other</a>`)
	contains(t, render(t, "see [[Other|elsewhere]]", other), `href="/note-2">elsewhere</a>`)
	contains(t, render(t, "see [[Nowhere]]", other), `<span class="note-reference is-unresolved">Nowhere</span>`)
}

func TestWikilinkResolvesAnAlias(t *testing.T) {
	other := Document{ID: "note-2", Title: "Other", Content: "---\naliases: [Nickname]\n---\nbody"}
	contains(t, render(t, "see [[Nickname]]", other), `href="/note-2"`)
}

func TestAmbiguousTitleStaysUnresolved(t *testing.T) {
	a := Document{ID: "note-2", Title: "Twin", Content: "one"}
	b := Document{ID: "note-3", Title: "Twin", Content: "two"}
	contains(t, render(t, "see [[Twin]]", a, b), `<span class="note-reference is-unresolved">Twin</span>`)
}

func TestNoteEmbedInlinesTheTarget(t *testing.T) {
	other := Document{ID: "note-2", Title: "Other", Content: "## Part\nembedded body"}
	got := render(t, "![[Other]]", other)
	contains(t, got, `<section class="note-embed"><strong>Other</strong>`)
	contains(t, got, "embedded body")
}

func TestNoteEmbedSection(t *testing.T) {
	other := Document{ID: "note-2", Title: "Other", Content: "# One\nfirst\n# Two\nsecond"}
	got := render(t, "![[Other#Two]]", other)
	contains(t, got, "second")
	if strings.Contains(got, "first") {
		t.Errorf("the section embed pulled in the other heading:\n%s", got)
	}
}

func TestCircularEmbedStops(t *testing.T) {
	other := Document{ID: "note-2", Title: "Other", Content: "![[Subject]]"}
	got := render(t, "![[Other]]", other)
	contains(t, got, "circular note embed: Subject")
}

func TestNoteURL(t *testing.T) {
	if got := NoteURL("https://twozero.example/", "abc"); got != "https://twozero.example/abc" {
		t.Fatalf("NoteURL = %q", got)
	}
}

// ── service + handler ──────────────────────────────────────────────────────

type fakeNotes struct {
	notes   []notes.Note
	listErr error
}

func (f *fakeNotes) GetByID(_ context.Context, id string) (notes.Note, error) {
	for _, n := range f.notes {
		if n.ID == id {
			return n, nil
		}
	}
	return notes.Note{}, shared.NotFound("note " + id + " not found")
}

func (f *fakeNotes) List(context.Context) ([]notes.Note, error) {
	if f.listErr != nil {
		return nil, f.listErr
	}
	return f.notes, nil
}

func serve(t *testing.T, reader NoteReader, path string) *httptest.ResponseRecorder {
	t.Helper()
	router := chi.NewRouter()
	NewHandler(NewService(reader, testBase)).RegisterRoutes(router)
	res := httptest.NewRecorder()
	router.ServeHTTP(res, httptest.NewRequest(http.MethodGet, path, nil))
	return res
}

func TestNotePageServesReadOnlyHTML(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "abc", Title: "Meeting/Kickoff", Content: "# Agenda\n- one", IsPublic: true}}}
	res := serve(t, reader, "/abc")

	if res.Code != http.StatusOK {
		t.Fatalf("status = %d", res.Code)
	}
	if ct := res.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Fatalf("content type = %q", ct)
	}
	if robots := res.Header().Get("X-Robots-Tag"); !strings.Contains(robots, "noindex") {
		t.Fatalf("X-Robots-Tag = %q", robots)
	}
	body := res.Body.String()
	contains(t, body, "<title>Meeting/Kickoff</title>")
	contains(t, body, `<span class="share-badge">read-only</span>`)
	contains(t, body, "<h1>Agenda</h1>")
	contains(t, body, "<li>one</li>")
	// View-only: nothing on the page can edit the note.
	for _, editable := range []string{"<form", "<textarea", "contenteditable"} {
		if strings.Contains(body, editable) {
			t.Errorf("the share page exposes %q", editable)
		}
	}
}

func TestNotePageHidesFrontmatter(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "abc", Title: "Subject", Content: "---\ntags: [x]\n---\nbody", IsPublic: true}}}
	body := serve(t, reader, "/abc").Body.String()
	contains(t, body, "body")
	if strings.Contains(body, "tags: [x]") {
		t.Errorf("frontmatter leaked into the page:\n%s", body)
	}
}

func TestNotePageStillRendersWhenTheListFails(t *testing.T) {
	reader := &fakeNotes{
		notes:   []notes.Note{{ID: "abc", Title: "Subject", Content: "body", IsPublic: true}},
		listErr: errors.New("boom"),
	}
	res := serve(t, reader, "/abc")
	if res.Code != http.StatusOK {
		t.Fatalf("status = %d", res.Code)
	}
	contains(t, res.Body.String(), "body")
}

func TestMissingNoteRendersAnErrorPage(t *testing.T) {
	res := serve(t, &fakeNotes{}, "/nope")
	if res.Code != http.StatusNotFound {
		t.Fatalf("status = %d", res.Code)
	}
	contains(t, res.Body.String(), "note not available")
	if strings.Contains(res.Body.String(), `"code"`) {
		t.Errorf("the share route answered with the JSON envelope:\n%s", res.Body.String())
	}
}

// ── the public toggle ──────────────────────────────────────────────────────

func TestPrivateNoteHasNoPage(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "abc", Title: "Private thoughts", Content: "secret", IsPublic: false}}}
	res := serve(t, reader, "/abc")

	if res.Code != http.StatusNotFound {
		t.Fatalf("status = %d, want 404", res.Code)
	}
	body := res.Body.String()
	for _, secret := range []string{"Private thoughts", "secret"} {
		if strings.Contains(body, secret) {
			t.Errorf("the 404 page leaked %q", secret)
		}
	}
	// Indistinguishable from a note that never existed, so a link cannot be
	// used to probe which ids are real.
	missing := serve(t, reader, "/11111111-1111-1111-1111-111111111111")
	if missing.Body.String() != body {
		t.Error("an unshared note answers differently from an unknown one")
	}
}

func TestUnpublishingBreaksTheLink(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "abc", Title: "Subject", Content: "body", IsPublic: true}}}
	if got := serve(t, reader, "/abc").Code; got != http.StatusOK {
		t.Fatalf("published status = %d", got)
	}
	reader.notes[0].IsPublic = false
	if got := serve(t, reader, "/abc").Code; got != http.StatusNotFound {
		t.Fatalf("unpublished status = %d, want 404", got)
	}
}

func TestAPublicPageNeverExposesAPrivateNote(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "pub", Title: "Public", Content: "link [[Private]] and embed:\n\n![[Private]]", IsPublic: true},
		{ID: "priv", Title: "Private", Content: "the private body", IsPublic: false},
	}}
	body := serve(t, reader, "/pub").Body.String()

	// The embed must inline nothing …
	if strings.Contains(body, "the private body") {
		t.Errorf("an embed leaked the private note's content:\n%s", body)
	}
	// … and the link must not offer a way in.
	if strings.Contains(body, `href="/priv"`) {
		t.Errorf("a wikilink pointed at the private note:\n%s", body)
	}
	// The link text the author typed stays, as inert text.
	contains(t, body, `<span class="note-reference is-unresolved">Private</span>`)
}

func TestAPublicPageStillLinksPublicNotes(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "a", Title: "Alpha", Content: "see [[Beta]]", IsPublic: true},
		{ID: "b", Title: "Beta", Content: "beta body", IsPublic: true},
	}}
	contains(t, serve(t, reader, "/a").Body.String(), `href="/b">Beta</a>`)
}

func TestTheGraphStillShowsPrivateNotes(t *testing.T) {
	// The graph carries no titles or ids, so it is the whole shape either way.
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "a", Title: "Alpha", Content: "see [[Beta]]", IsPublic: false},
		{ID: "b", Title: "Beta", Content: "back to [[Alpha]]", IsPublic: false},
	}}
	contains(t, serve(t, reader, GraphPath).Body.String(), `{"notes":2,"missing":0,"edges":[[0,1]]}`)
}

func TestVideoEmbeds(t *testing.T) {
	for _, md := range []string{
		`![Holiday|320](file:clip "video")`,
		`![clip.mp4|320](file:clip)`,
		`![[file:clip|clip.mp4|320]]`,
	} {
		got := render(t, md)
		contains(t, got, `<video controls playsinline preload="metadata"`)
		contains(t, got, `src="`+testBase+`/files/clip/content" width="320"`)
		if strings.Contains(got, "<img") {
			t.Fatal(got)
		}
	}
	contains(t, render(t, "`![clip.mp4](file:clip)`"), "<code>")
}

// ── the public door's routes ───────────────────────────────────────────────

func TestLegacyNoteLinkRedirectsToTheNoteRoute(t *testing.T) {
	// A note's link used to be /share/note/<id>; links already pasted must land
	// on /<id>, whether the note exists or not (the target answers for itself).
	for _, id := range []string{"abc", "11111111-1111-1111-1111-111111111111"} {
		res := serve(t, &fakeNotes{}, "/share/note/"+id)
		if res.Code != http.StatusMovedPermanently {
			t.Fatalf("%s: status = %d, want 301", id, res.Code)
		}
		if got := res.Header().Get("Location"); got != "/"+id {
			t.Fatalf("%s: Location = %q, want %q", id, got, "/"+id)
		}
	}
}

func TestPrivateDeletedAndMissingNotesAnswerIdentically(t *testing.T) {
	// "deleted" is a note the repository no longer returns, the same as "missing".
	reader := &fakeNotes{notes: []notes.Note{{ID: "priv", Title: "Private thoughts", Content: "secret", IsPublic: false}}}
	private := serve(t, reader, "/priv")
	missing := serve(t, reader, "/gone")
	if private.Code != http.StatusNotFound || missing.Code != http.StatusNotFound {
		t.Fatalf("private = %d, missing = %d, want 404 both", private.Code, missing.Code)
	}
	if private.Body.String() != missing.Body.String() {
		t.Errorf("private and missing notes answer differently:\n%s\n---\n%s", private.Body.String(), missing.Body.String())
	}
	for key, want := range private.Header() {
		if got := missing.Header()[key]; len(got) != len(want) || (len(got) > 0 && got[0] != want[0]) {
			t.Errorf("header %s differs: %v vs %v", key, want, got)
		}
	}
}
