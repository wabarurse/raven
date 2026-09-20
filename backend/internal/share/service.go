package share

import (
	"context"
	"strconv"
	"strings"
	"unicode/utf8"

	"github.com/wabarurse/twozero2/internal/notes"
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
	// A missing or failing list only costs link resolution, never the page:
	// the note itself is what the reader followed the link for.
	all, err := s.notes.List(ctx)
	if err != nil {
		all = []notes.Note{note}
	}
	documents := make([]Document, 0, len(all)+1)
	seen := false
	for _, n := range all {
		documents = append(documents, Document{ID: n.ID, Title: n.Title, Content: n.Content})
		seen = seen || n.ID == note.ID
	}
	if !seen {
		documents = append(documents, Document{ID: note.ID, Title: note.Title, Content: note.Content})
	}
	return renderNotePage(documents, note.ID, s.base), nil
}

// GraphPage renders the anonymous shape of the whole note graph: no titles and
// no ids reach the browser, only how the notes are connected.
func (s *service) GraphPage(ctx context.Context) (string, error) {
	all, err := s.notes.List(ctx)
	if err != nil {
		return "", err
	}
	documents := make([]Document, 0, len(all))
	for _, n := range all {
		documents = append(documents, Document{ID: n.ID, Title: n.Title, Content: n.Content})
	}
	return renderGraphPage(documents), nil
}

// renderNotePage builds the whole HTML document for one note.
func renderNotePage(documents []Document, id, base string) string {
	idx := newIndex(documents)
	note := idx.byID[id]
	r := &renderer{idx: idx, base: base}

	content := stripFrontmatter(note.Content)
	body := r.render(content, note.ID, []string{note.ID})
	if strings.TrimSpace(body) == "" {
		body = `<p class="share-empty">This note is empty.</p>`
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
	page.WriteString(`<div class="share-navigation"><span class="share-badge">Read-only</span><span class="share-breadcrumb">`)
	if folder != "" {
		page.WriteString("<span>" + escape(folder) + " / </span>")
	}
	page.WriteString(escape(title) + `</span><span class="share-badge">TwoZero</span></div>`)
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
