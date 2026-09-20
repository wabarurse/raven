package share

import (
	"regexp"
	"strings"
)

// Document is the minimal note shape the share renderer needs. Mirrors
// NoteDocument in shared/notesEngine/src/knowledge.ts.
type Document struct {
	ID      string
	Title   string
	Content string
	// IsPublic is the note's share toggle. The index itself does not read it —
	// each caller decides which notes it may see, because the two pages differ:
	// a note page is built from public notes only (a `[[link]]` must not resolve
	// to a private note, and an `![[embed]]` must not inline one), while the
	// graph is anonymous and shows the whole shape.
	IsPublic bool
}

// publicOnly is the document set a shared note page may resolve against.
func publicOnly(documents []Document) []Document {
	out := make([]Document, 0, len(documents))
	for _, doc := range documents {
		if doc.IsPublic {
			out = append(out, doc)
		}
	}
	return out
}

type heading struct {
	title string
	level int
	from  int // byte offset of the '#'
	to    int // byte offset just past the heading line
}

// index resolves `[[wikilink]]` targets to notes the way the desktop app does:
// by `note:<id>`, by normalized title, or by a frontmatter alias, and only when
// exactly one note answers to the name.
type index struct {
	notes    []Document
	byID     map[string]*Document
	byName   map[string][]*Document
	headings map[string][]heading
}

var (
	frontmatterRe = regexp.MustCompile(`(?s)\A---\r?\n(.*?)\r?\n---(\r?\n|\z)`)
	aliasFieldRe  = regexp.MustCompile(`(?m)^aliases:[\t ]*(.*)$`)
	aliasItemRe   = regexp.MustCompile(`(?m)^[\t ]+-[\t ]+(.*)$`)
	headingRe     = regexp.MustCompile(`(?m)^ {0,3}(#{1,6})[\t ]+[^\r\n]*`)
	noteTargetRe  = regexp.MustCompile(`\Anote:(.+)\z`)
)

func normalizeName(text string) string {
	return strings.ToLower(strings.TrimSpace(text))
}

func newIndex(notes []Document) *index {
	idx := &index{
		notes:    notes,
		byID:     make(map[string]*Document, len(notes)),
		byName:   make(map[string][]*Document, len(notes)),
		headings: make(map[string][]heading, len(notes)),
	}
	for i := range notes {
		note := &idx.notes[i]
		idx.byID[note.ID] = note
		idx.byName[normalizeName(note.Title)] = append(idx.byName[normalizeName(note.Title)], note)
		for _, alias := range frontmatterAliases(note.Content) {
			key := normalizeName(alias)
			if key != "" {
				idx.byName[key] = append(idx.byName[key], note)
			}
		}
		idx.headings[note.ID] = parseHeadings(note.Content)
	}
	return idx
}

// frontmatterAliases reads the `aliases:` field of a YAML frontmatter block,
// accepting both the inline `[a, b]` form and a dashed list.
func frontmatterAliases(content string) []string {
	block := frontmatterRe.FindStringSubmatch(content)
	if block == nil {
		return nil
	}
	field := aliasFieldRe.FindStringSubmatchIndex(block[1])
	if field == nil {
		return nil
	}
	var aliases []string
	inline := strings.Trim(strings.TrimSpace(block[1][field[2]:field[3]]), "[]")
	for _, value := range strings.Split(inline, ",") {
		if value = unquote(value); value != "" {
			aliases = append(aliases, value)
		}
	}
	// A dashed list continues on the lines after the field until the next key.
	rest := block[1][field[1]:]
	for _, line := range strings.Split(rest, "\n") {
		item := aliasItemRe.FindStringSubmatch(line + "\n")
		if item == nil {
			if strings.TrimSpace(line) != "" {
				break
			}
			continue
		}
		if value := unquote(item[1]); value != "" {
			aliases = append(aliases, value)
		}
	}
	return aliases
}

func unquote(text string) string {
	text = strings.TrimSpace(text)
	if len(text) >= 2 && (text[0] == '\'' || text[0] == '"') && text[len(text)-1] == text[0] {
		return text[1 : len(text)-1]
	}
	return text
}

func parseHeadings(content string) []heading {
	var headings []heading
	for _, match := range headingRe.FindAllStringSubmatchIndex(content, -1) {
		raw := content[match[0]:match[1]]
		title := strings.TrimSpace(strings.TrimRight(strings.TrimLeft(raw, " "), " \t"))
		title = strings.TrimSpace(strings.TrimLeft(title, "#"))
		title = strings.TrimSpace(strings.TrimRight(title, "# \t"))
		if title == "" {
			continue
		}
		headings = append(headings, heading{
			title: title,
			level: match[3] - match[2],
			from:  match[0],
			to:    match[1],
		})
	}
	return headings
}

// resolve maps a wikilink target (possibly `Name#Section`) to a note. A name
// that matches more than one note stays unresolved, exactly as the desktop
// index treats an ambiguous title.
func (idx *index) resolve(target string) (*Document, string) {
	name, section := target, ""
	if hash := strings.Index(target, "#"); hash >= 0 {
		name, section = target[:hash], target[hash+1:]
	}
	name = strings.TrimSuffix(strings.TrimSpace(name), ".md")
	if name == "" {
		return nil, section
	}
	if typed := noteTargetRe.FindStringSubmatch(name); typed != nil {
		return idx.byID[typed[1]], section
	}
	if matches := idx.byName[normalizeName(name)]; len(matches) == 1 {
		return matches[0], section
	}
	return nil, section
}

// sectionContent slices the part of a note a `#heading` reference points at:
// the heading line through to the next heading of the same or higher level.
// A `^block` reference has no section view here, so the whole note is embedded.
func (idx *index) sectionContent(note *Document, section string) (string, bool) {
	if section == "" || strings.HasPrefix(section, "^") {
		return note.Content, true
	}
	for _, h := range idx.headings[note.ID] {
		if normalizeName(h.title) != normalizeName(section) {
			continue
		}
		end := len(note.Content)
		for _, next := range idx.headings[note.ID] {
			if next.from > h.from && next.level <= h.level {
				end = next.from
				break
			}
		}
		return note.Content[h.from:end], true
	}
	return "", false
}
