package share

import (
	"net/http"
	"reflect"
	"strings"
	"testing"

	"github.com/wabarurse/twozero2/internal/notes"
)

func doc(id, title, content string) Document {
	return Document{ID: id, Title: title, Content: content}
}

func TestReferencesFindsNoteTargets(t *testing.T) {
	got := references("see [[Alpha]], [[Beta|renamed]], [[Gamma#Section]] and [Delta](Delta.md)")
	want := []string{"Alpha", "Beta", "Gamma", "Delta"}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("references = %v, want %v", got, want)
	}
}

func TestReferencesIgnoresNonNotes(t *testing.T) {
	cases := map[string]string{
		"attachment":    "![[file:abc123]]",
		"hnote":         "[[hnote:abc123]]",
		"external link": "[site](https://example.com)",
		"plain path":    "[readme](../readme.txt)",
		"self link":     "[[#Heading]]",
		"inline code":   "`[[Alpha]]`",
		"fenced code":   "```\n[[Alpha]]\n```",
		"comment":       "%%[[Alpha]]%%",
	}
	for name, content := range cases {
		t.Run(name, func(t *testing.T) {
			if got := references(content); len(got) != 0 {
				t.Errorf("references = %v, want none", got)
			}
		})
	}
}

func TestBuildShapeLinksNotesByIndex(t *testing.T) {
	got := buildShape([]Document{
		doc("a", "Alpha", "see [[Beta]]"),
		doc("b", "Beta", "see [[Gamma]]"),
		doc("c", "Gamma", "the end"),
	})
	want := shape{Notes: 3, Missing: 0, Edges: [][2]int{{0, 1}, {1, 2}}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("shape = %+v, want %+v", got, want)
	}
}

func TestBuildShapeKeepsUnresolvedTargetsAsNodes(t *testing.T) {
	got := buildShape([]Document{
		doc("a", "Alpha", "see [[Nowhere]]"),
		doc("b", "Beta", "also [[Nowhere]]"),
	})
	// One shared "missing" node after the two notes, joined to both.
	want := shape{Notes: 2, Missing: 1, Edges: [][2]int{{0, 2}, {1, 2}}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("shape = %+v, want %+v", got, want)
	}
}

func TestBuildShapeDropsOrphansSelfLinksAndDuplicates(t *testing.T) {
	got := buildShape([]Document{
		doc("a", "Alpha", "[[Beta]] and [[Beta]] again, plus [[Alpha]]"),
		doc("b", "Beta", "back to [[Alpha]]"),
		doc("c", "Lonely", "no links here"),
	})
	// Alpha↔Beta once; the self link and the unlinked note are gone.
	want := shape{Notes: 2, Missing: 0, Edges: [][2]int{{0, 1}}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("shape = %+v, want %+v", got, want)
	}
}

func TestBuildShapeRenumbersAroundDroppedNotes(t *testing.T) {
	// The orphan sits between two linked notes, so the indices must shift.
	got := buildShape([]Document{
		doc("a", "Alpha", "see [[Gamma]]"),
		doc("b", "Lonely", "nothing"),
		doc("c", "Gamma", "see [[Missing]]"),
	})
	want := shape{Notes: 2, Missing: 1, Edges: [][2]int{{0, 1}, {1, 2}}}
	if !reflect.DeepEqual(got, want) {
		t.Fatalf("shape = %+v, want %+v", got, want)
	}
}

func TestGraphPageLeaksNoNames(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "11111111-1111-1111-1111-111111111111", Title: "Secret Project", Content: "see [[Private Diary]]"},
		{ID: "22222222-2222-2222-2222-222222222222", Title: "Private Diary", Content: "back to [[Secret Project]]"},
	}}
	res := serve(t, reader, GraphPath)

	if res.Code != http.StatusOK {
		t.Fatalf("status = %d", res.Code)
	}
	body := res.Body.String()
	for _, secret := range []string{"Secret Project", "Private Diary", "11111111-1111-1111-1111-111111111111", "22222222-2222-2222-2222-222222222222"} {
		if strings.Contains(body, secret) {
			t.Errorf("the graph page leaked %q", secret)
		}
	}
	// What it does carry is the shape: two nodes and the edge between them.
	contains(t, body, `window.__TWOZERO_GRAPH__ = {"notes":2,"missing":0,"edges":[[0,1]]}`)
	contains(t, body, "Names are hidden")
}

func TestGraphPageServesReadOnlyHTML(t *testing.T) {
	res := serve(t, &fakeNotes{notes: []notes.Note{{ID: "a", Title: "Alpha", Content: "alone"}}}, GraphPath)

	if ct := res.Header().Get("Content-Type"); !strings.HasPrefix(ct, "text/html") {
		t.Fatalf("content type = %q", ct)
	}
	if robots := res.Header().Get("X-Robots-Tag"); !strings.Contains(robots, "noindex") {
		t.Fatalf("X-Robots-Tag = %q", robots)
	}
	body := res.Body.String()
	contains(t, body, `<span class="share-badge">Read-only</span>`)
	contains(t, body, `<canvas id="graph">`)
	// An unlinked note is an orphan, which the desktop graph hides too.
	contains(t, body, `{"notes":0,"missing":0,"edges":[]}`)
}

func TestGraphURL(t *testing.T) {
	if got := GraphURL("https://twozero.example/"); got != "https://twozero.example/share/graph" {
		t.Fatalf("GraphURL = %q", got)
	}
}
