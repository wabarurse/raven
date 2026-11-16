package share

import (
	"net/http"
	"strings"
	"testing"

	"github.com/wabarurse/raven/internal/keyset/keysettest"
	"github.com/wabarurse/raven/internal/notes"
)

// E3: the share pages never parse, index or show ciphertext. Plaintext notes
// keep every share feature (the rest of this package's tests); the in-browser
// page for encrypted notes is phase E7.

func TestEncryptedPublicNoteShowsNoCiphertext(t *testing.T) {
	title, content := keysettest.Envelope(1, 10), keysettest.Envelope(1, 60)
	reader := &fakeNotes{notes: []notes.Note{{ID: "enc", Title: title, Content: content, IsPublic: true}}}
	for _, path := range []string{"/share/note/enc", GraphPath + "/enc"} {
		res := serve(t, reader, path)
		if res.Code != http.StatusOK {
			t.Fatalf("%s: status %d", path, res.Code)
		}
		body := res.Body.String()
		if strings.Contains(body, "rv1:") || strings.Contains(body, title[4:30]) {
			t.Fatalf("%s leaked ciphertext:\n%s", path, body)
		}
		contains(t, body, "end-to-end encrypted")
	}
	// Private stays a 404 whether encrypted or not.
	reader.notes[0].IsPublic = false
	if res := serve(t, reader, "/share/note/enc"); res.Code != http.StatusNotFound {
		t.Fatalf("private encrypted note: %d", res.Code)
	}
}

func TestEncryptedNotesStayOutOfTheIndexAndGraphs(t *testing.T) {
	// An encrypted note whose ciphertext happens to contain "[[" text can't
	// exist (base64url), but its title must not resolve a link either.
	enc := notes.Note{ID: "33333333-3333-3333-3333-333333333333", Title: keysettest.Envelope(1, 10), Content: keysettest.Envelope(1, 40), IsPublic: true}
	reader := &fakeNotes{notes: []notes.Note{
		{ID: "11111111-1111-1111-1111-111111111111", Title: "Alpha", Content: "see [[Beta]] and [[" + enc.Title + "]]", IsPublic: true},
		{ID: "22222222-2222-2222-2222-222222222222", Title: "Beta", Content: "back to [[Alpha]]", IsPublic: true},
		enc,
	}}
	page := serve(t, reader, "/share/note/11111111-1111-1111-1111-111111111111").Body.String()
	contains(t, page, `/share/note/22222222-2222-2222-2222-222222222222`)
	if strings.Contains(page, "/share/note/"+enc.ID) {
		t.Fatal("a wiki link resolved to an encrypted note")
	}
	// The anonymous graph counts only the readable notes: 2 notes + the
	// unresolved target, never a dot per encrypted note.
	graph := serve(t, reader, GraphPath).Body.String()
	contains(t, graph, `"notes":2`)
	sub := serve(t, reader, GraphPath+"/11111111-1111-1111-1111-111111111111").Body.String()
	if strings.Contains(sub, enc.ID) || strings.Contains(sub, "rv1:") {
		t.Fatal("the local graph exposed the encrypted note")
	}
}

// Review should-fix 7: a plaintext note that merely starts with "rv1:" is a
// normal note on the share pages (only a real envelope is hidden).
func TestRv1LookingPlaintextStillShares(t *testing.T) {
	reader := &fakeNotes{notes: []notes.Note{{ID: "p", Title: "rv1: launch", Content: "rv1: plan **bold**", IsPublic: true}}}
	page := serve(t, reader, "/share/note/p").Body.String()
	contains(t, page, "<title>rv1: launch</title>")
	contains(t, page, "<strong>bold</strong>")
}
