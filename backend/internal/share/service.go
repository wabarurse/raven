package share

import (
	"context"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/wabarurse/raven/internal/keyset"
	"github.com/wabarurse/raven/internal/notes"
	"github.com/wabarurse/raven/internal/shared"
)

// NoteReader is the slice of notes.Service the share pages need: the note being
// shared, plus every note, so `[[wikilinks]]` and `![[embeds]]` resolve exactly
// as they do in the desktop app.
type NoteReader interface {
	GetByID(ctx context.Context, id string) (notes.Note, error)
	List(ctx context.Context) ([]notes.Note, error)
}

// Service renders the read-only web views.
type Service interface {
	NotePage(ctx context.Context, id string) (string, error)
	GraphPage(ctx context.Context) (string, error)
	// SubgraphPage is the local graph around one published note (WAB-251).
	SubgraphPage(ctx context.Context, id string, depth int) (string, error)
}

type service struct {
	notes NoteReader
	base  string
}

func NewService(reader NoteReader, apiPublicBaseURL string) Service {
	return &service{notes: reader, base: strings.TrimSuffix(apiPublicBaseURL, "/")}
}

func (s *service) NotePage(ctx context.Context, id string) (string, error) {
	note, err := s.notes.GetByID(ctx, id)
	if err != nil {
		return "", err
	}
	// A private note has no web page. Same answer as an id that does not exist,
	// so a link cannot be used to tell "never existed" from "not shared".
	if !note.IsPublic {
		return "", shared.NotFound("note " + id + " is not shared")
	}
	// An end-to-end encrypted note can't be rendered by the server. Its
	// in-browser page (fragment key) is phase E7; until then say so plainly
	// rather than show ciphertext.
	if encrypted(note) {
		return encryptedPage(), nil
	}
	// A missing or failing list only costs link resolution, never the page:
	// the note itself is what the reader followed the link for.
	all, err := s.notes.List(ctx)
	if err != nil {
		all = []notes.Note{note}
	}
	// Only public notes are visible to this page: an unresolved `[[link]]`
	// renders as inert text and an `![[embed]]` of a private note inlines
	// nothing, so one shared note can never expose another.
	documents := make([]Document, 0, len(all)+1)
	seen := false
	for _, n := range all {
		if encrypted(n) {
			continue
		}
		documents = append(documents, Document{ID: n.ID, Title: n.Title, Content: n.Content, IsPublic: n.IsPublic})
		seen = seen || n.ID == note.ID
	}
	if !seen {
		documents = append(documents, Document{ID: note.ID, Title: note.Title, Content: note.Content, IsPublic: true})
	}
	return renderNotePage(publicOnly(documents), note.ID, s.base), nil
}

// GraphPage renders the anonymous shape of the whole note graph: no titles and
// no ids reach the browser, only how the notes are connected.
func (s *service) GraphPage(ctx context.Context) (string, error) {
	all, err := s.notes.List(ctx)
	if err != nil {
		return "", err
	}
	// The graph is anonymous — counts and index pairs, no titles or ids — so it
	// shows the whole shape, public notes and private alike.
	documents := make([]Document, 0, len(all))
	for _, n := range all {
		if encrypted(n) {
			continue
		}
		documents = append(documents, Document{ID: n.ID, Title: n.Title, Content: n.Content, IsPublic: n.IsPublic})
	}
	return renderGraphPage(documents), nil
}

// SubgraphPage renders the notes around one note. Like a note page it exists
// only for a published note — a private one answers exactly as an unknown id
// does — and it names only public notes; everything else is an anonymous dot.
func (s *service) SubgraphPage(ctx context.Context, id string, depth int) (string, error) {
	note, err := s.notes.GetByID(ctx, id)
	if err != nil {
		return "", err
	}
	if !note.IsPublic {
		return "", shared.NotFound("note " + id + " is not shared")
	}
	if encrypted(note) {
		return encryptedPage(), nil
	}
	all, err := s.notes.List(ctx)
	if err != nil {
		return "", err
	}
	documents := make([]Document, 0, len(all)+1)
	seen := false
	for _, n := range all {
		if encrypted(n) {
			continue
		}
		documents = append(documents, Document{ID: n.ID, Title: n.Title, Content: n.Content, IsPublic: n.IsPublic})
		seen = seen || n.ID == note.ID
	}
	if !seen {
		documents = append(documents, Document{ID: note.ID, Title: note.Title, Content: note.Content, IsPublic: true})
	}
	return renderSubgraphPage(documents, note.ID, depth), nil
}

// encrypted reports whether a note carries end-to-end ciphertext (SPEC §6.4).
// Such notes never enter the share index or the graphs: the server can't read
// their links, headings or aliases, and must never parse ciphertext as Markdown.
func encrypted(n notes.Note) bool {
	return keyset.AnyEnvelope(n.Title, n.Content)
}

// encryptedPage stands in for a published end-to-end encrypted note until
// phase E7 renders it in the reader's browser.
func encryptedPage() string {
	return "<!doctype html>\n<html lang=\"en\">\n<head>" +
		`<meta charset="utf-8" /><meta name="viewport" content="width=device-width, initial-scale=1" />` +
		`<meta name="robots" content="noindex, nofollow" /><title>encrypted note</title>` +
		"<style>" + pageCSS + "</style></head>\n<body>" +
		`<div class="share-navigation"><span class="share-badge">read-only</span>` +
		`<span class="share-breadcrumb">encrypted note</span><span class="share-badge">raven</span></div>` +
		`<div class="share-scroll"><h1 class="share-title">encrypted note</h1>` +
		`<main><p class="share-empty">this note is end-to-end encrypted, so the server can't show it. open it in raven.</p></main></div>` +
		"</body>\n</html>"
}

// renderNotePage builds the whole HTML document for one note.
func renderNotePage(documents []Document, id, base string) string {
	idx := newIndex(documents)
	note := idx.byID[id]
	r := &renderer{idx: idx, base: base}

	content := stripFrontmatter(note.Content)
	body := r.render(content, note.ID, []string{note.ID})
	if strings.TrimSpace(body) == "" {
		body = `<p class="share-empty">this note is empty.</p>`
	}

	title := note.Title
	folder := ""
	if cut := strings.LastIndex(title, "/"); cut >= 0 {
		folder = title[:cut]
		title = title[cut+1:]
	}

	var page strings.Builder
	page.WriteString("<!doctype html>\n<html lang=\"en\">\n<head>\n")
	page.WriteString(`<meta charset="utf-8" />`)
	page.WriteString(`<meta name="viewport" content="width=device-width, initial-scale=1" />`)
	page.WriteString(`<meta name="robots" content="noindex, nofollow" />`)
	page.WriteString("<title>" + escape(note.Title) + "</title>")
	page.WriteString("<style>" + pageCSS + "</style>\n</head>\n<body>\n")
	page.WriteString(`<div class="share-navigation"><span class="share-badge">read-only</span><span class="share-breadcrumb">`)
	if folder != "" {
		page.WriteString("<span>" + escape(folder) + " / </span>")
	}
	page.WriteString(escape(title) + `</span><span class="share-badge">raven</span></div>`)
	page.WriteString(`<div class="share-scroll"><h1 class="share-title">` + escape(note.Title) + "</h1>")
	page.WriteString("<main>" + body + "</main></div>")
	page.WriteString(`<footer class="share-status"><span>` + strconv.Itoa(wordCount(content)) +
		` words</span><span>` + strconv.Itoa(utf8.RuneCountInString(content)) + ` characters</span></footer>`)
	page.WriteString("\n</body>\n</html>")
	return page.String()
}

// stripFrontmatter removes a leading YAML block. The desktop editor hides it in
// reading mode, so a reader on the web should not be shown it either.
func stripFrontmatter(content string) string {
	if loc := frontmatterRe.FindStringIndex(content); loc != nil && loc[0] == 0 {
		return content[loc[1]:]
	}
	return content
}

func wordCount(content string) int {
	return len(strings.Fields(content))
}
