package share

import (
	"net/http"
	"reflect"
	"strings"
	"testing"

	"github.com/wabarurse/twozero2/internal/notes"
)

func pub(id, title, content string) Document {
	return Document{ID: id, Title: title, Content: content, IsPublic: true}
}

// A hub and its ring: focus ↔ b, focus ↔ c, b ↔ c (a neighbour link), c ↔ d
// (two steps out), d ↔ e (three steps out), plus a note nowhere near.
func ringDocs() []Document {
	return []Document{
		pub("focus", "Focus", "[[Bravo]] [[Charlie]]"),
		pub("b", "Bravo", "[[Charlie]]"),
		doc("c", "Charlie", "[[Delta]] and [[Nowhere]]"),
		pub("d", "Delta", "[[Echo]]"),
		pub("e", "Echo", ""),
		pub("far", "Far", "[[Echo]]"),
	}
}

func TestBuildSubgraphDepthOneIsAStarAroundTheFocus(t *testing.T) {
	got, ok := buildSubgraph(ringDocs(), "focus", 1)
	if !ok {
		t.Fatal("focus not found")
	}
	want := localShape{
		Focus: 0, Depth: 1,
		Nodes: []localNode{
			{Label: "Focus", Href: "/share/note/focus"},
			{Label: "Bravo", Href: "/share/note/b"},
			{}, // Charlie is private: no label, no href
		},
		// Bravo ↔ Charlie is a link between two outermost nodes, never walked.
		Edges: [][2]int{{0, 1}, {0, 2}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("subgraph = %+v, want %+v", got, want)
	}
}

func TestBuildSubgraphDepthTwoWalksNeighbourLinks(t *testing.T) {
	got, ok := buildSubgraph(ringDocs(), "focus", 2)
	if !ok {
		t.Fatal("focus not found")
	}
	want := localShape{
		Focus: 0, Depth: 2,
		Nodes: []localNode{
			{Label: "Focus", Href: "/share/note/focus"},
			{Label: "Bravo", Href: "/share/note/b"},
			{},
			{Label: "Delta", Href: "/share/note/d"},
			{Missing: true}, // "Nowhere", reached through Charlie
		},
		// Bravo ↔ Charlie is walked now (both one step out); Delta ↔ Echo is not.
		Edges: [][2]int{{0, 1}, {0, 2}, {1, 2}, {2, 3}, {2, 4}},
	}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("subgraph = %+v, want %+v", got, want)
	}
}

func TestBuildSubgraphKeepsAnUnlinkedFocus(t *testing.T) {
	got, ok := buildSubgraph([]Document{pub("lonely", "Lonely", "nothing"), pub("x", "X", "[[Y]]")}, "lonely", 3)
	if !ok {
		t.Fatal("focus not found")
	}
	want := localShape{Focus: 0, Depth: 3, Nodes: []localNode{{Label: "Lonely", Href: "/share/note/lonely"}}, Edges: [][2]int{}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("subgraph = %+v, want %+v", got, want)
	}
}

func TestBuildSubgraphUnknownFocus(t *testing.T) {
	if _, ok := buildSubgraph(ringDocs(), "nope", 1); ok {
		t.Fatal("an unknown focus produced a subgraph")
	}
}

func TestClampSubgraphDepth(t *testing.T) {
	for in, want := range map[int]int{-3: 1, 0: 1, 1: 1, 3: 3, 5: 5, 9: 5} {
		if got := ClampSubgraphDepth(in); got != want {
			t.Errorf("ClampSubgraphDepth(%d) = %d, want %d", in, got, want)
		}
	}
}

func TestSubgraphPageNamesPublicNotesOnly(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "11111111-1111-1111-1111-111111111111", Title: "Shared Plan", Content: "see [[Private Diary]] and [[Open Book]]", IsPublic: true},
		{ID: "22222222-2222-2222-2222-222222222222", Title: "Private Diary", Content: "back to [[Shared Plan]]"},
		{ID: "33333333-3333-3333-3333-333333333333", Title: "Open Book", Content: "", IsPublic: true},
	}}
	res := serve(t, reader, SubgraphPath("11111111-1111-1111-1111-111111111111"))

	if res.Code != http.StatusOK {
		t.Fatalf("status = %d", res.Code)
	}
	body := res.Body.String()
	for _, secret := range []string{"Private Diary", "22222222-2222-2222-2222-222222222222"} {
		if strings.Contains(body, secret) {
			t.Errorf("the subgraph page leaked %q", secret)
		}
	}
	contains(t, body, "<title>Shared Plan · Graph</title>")
	contains(t, body, `<span class="share-breadcrumb">Local graph · Shared Plan</span>`)
	contains(t, body, `window.__TWOZERO_GRAPH__ = {"focus":0,"depth":1,"nodes":[`+
		`{"label":"Shared Plan","href":"/share/note/11111111-1111-1111-1111-111111111111"},`+
		`{},`+
		`{"label":"Open Book","href":"/share/note/33333333-3333-3333-3333-333333333333"}],`+
		`"edges":[[0,1],[0,2]]}`)
	contains(t, body, "Only public notes are named")
	if robots := res.Header().Get("X-Robots-Tag"); !strings.Contains(robots, "noindex") {
		t.Fatalf("X-Robots-Tag = %q", robots)
	}
}

func TestSubgraphPageReadsDepthFromTheQuery(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "a", Title: "A", Content: "[[B]]", IsPublic: true},
		{ID: "b", Title: "B", Content: "[[C]]", IsPublic: true},
		{ID: "c", Title: "C", Content: "", IsPublic: true},
	}}
	contains(t, serve(t, reader, "/share/graph/a?depth=2").Body.String(), `"depth":2,"nodes":[{"label":"A"`)
	contains(t, serve(t, reader, "/share/graph/a?depth=2").Body.String(), `"edges":[[0,1],[1,2]]`)
	// Out of range or junk falls back to the default rather than erroring.
	contains(t, serve(t, reader, "/share/graph/a?depth=99").Body.String(), `"depth":5,`)
	contains(t, serve(t, reader, "/share/graph/a?depth=lots").Body.String(), `"depth":1,`)
}

func TestSubgraphPageIs404ForAPrivateNoteAndAnUnknownIdAlike(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "hidden", Title: "Hidden", Content: "[[Other]]"},
		{ID: "other", Title: "Other", Content: "", IsPublic: true},
	}}
	private := serve(t, reader, SubgraphPath("hidden"))
	unknown := serve(t, reader, SubgraphPath("never-existed"))
	if private.Code != http.StatusNotFound || unknown.Code != http.StatusNotFound {
		t.Fatalf("status = %d / %d, want 404 / 404", private.Code, unknown.Code)
	}
	if private.Body.String() != unknown.Body.String() {
		t.Fatal("a private note's subgraph answers differently from an unknown id")
	}
	if strings.Contains(private.Body.String(), "Hidden") {
		t.Fatal("the error page named the private note")
	}
}

func TestSubgraphPageTitleIsEscaped(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "a", Title: "<script>alert(1)</script>", Content: "[[B]]", IsPublic: true}}}
	body := serve(t, reader, SubgraphPath("a")).Body.String()
	if strings.Contains(body, "<script>alert(1)</script>") {
		t.Fatalf("raw markup survived into the page:\n%s", body)
	}
	contains(t, body, "&lt;script&gt;")
	// encoding/json escapes angle brackets, so the payload cannot close the script element either.
	contains(t, body, `"label":"\u003cscript\u003ealert(1)\u003c/script\u003e"`)
}

func TestSubgraphURL(t *testing.T) {
	if got := SubgraphURL("https://twozero.example/", "abc"); got != "https://twozero.example/share/graph/abc" {
		t.Fatalf("SubgraphURL = %q", got)
	}
}
