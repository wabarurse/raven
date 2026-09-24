package share

import (
	"regexp"
	"strings"
)

// The shared graph link is deliberately anonymous: it shows how the notes hang
// together and nothing else. The payload below carries no titles, no ids and no
// text — only how many nodes there are and which index pairs are joined — so
// there is nothing on the page to read a note's name out of, and no id a viewer
// could feed back to /share/note/{id}.
//
// The shape mirrors what the desktop graph draws with its Notes scope at the
// default settings (shared/graph/src/model.ts `buildGraph`): note-to-note
// references only, unresolved link targets kept as their own nodes, tags and
// attachments left out, and orphans hidden.
type shape struct {
	// Notes is the number of real notes; they are node indices [0, Notes).
	Notes int `json:"notes"`
	// Missing is the number of link targets no note answers to; they follow the
	// notes, at indices [Notes, Notes+Missing).
	Missing int `json:"missing"`
	// Edges joins two node indices. Undirected: the desktop draws no arrowheads
	// at the default settings.
	Edges [][2]int `json:"edges"`
}

var (
	// Code and `%%comments%%` are not prose: a `[[link]]` inside them is text,
	// not a reference. Mirrors proseMask in shared/notesEngine/src/knowledge.ts.
	maskRe = regexp.MustCompile("(?s)```[^\\n]*\\n.*?\\n```|~~~[^\\n]*\\n.*?\\n~~~|`+[^`]*`+|%%.*?%%|<!--.*?-->")

	wikiRefRe = regexp.MustCompile(`!?\[\[([^\]\n]+)\]\]`)
	mdRefRe   = regexp.MustCompile(`!?\[([^\]\n]+)\]\(([^\s)]+)\)`)
	schemeRe  = regexp.MustCompile(`(?i)^[a-z][a-z\d+.-]*:|^//`)
	mdSuffix  = regexp.MustCompile(`(?i)\.md$`)
	// Targets that belong to another entity: out of scope for a notes graph.
	otherEntityRe = regexp.MustCompile(`^(hnote|file|email):`)
)

// references lists the note targets one note's body points at, in document
// order, with duplicates kept (the caller dedupes edges).
func references(content string) []string {
	prose := maskRe.ReplaceAllString(content, "")
	var targets []string

	add := func(target string) {
		if hash := strings.Index(target, "#"); hash >= 0 {
			target = target[:hash]
		}
		target = strings.TrimSpace(mdSuffix.ReplaceAllString(strings.TrimSpace(target), ""))
		// An empty target is a link into this same note; another entity's is
		// not part of a notes graph.
		if target == "" || otherEntityRe.MatchString(target) {
			return
		}
		targets = append(targets, target)
	}

	for _, m := range wikiRefRe.FindAllStringSubmatch(prose, -1) {
		add(strings.SplitN(m[1], "|", 2)[0])
	}
	for _, m := range mdRefRe.FindAllStringSubmatch(prose, -1) {
		href := m[2]
		if schemeRe.MatchString(href) {
			continue
		}
		// Only a link to another note counts; a plain relative path does not.
		if !strings.HasPrefix(href, "#") && !mdSuffix.MatchString(strings.SplitN(href, "#", 2)[0]) {
			continue
		}
		add(href)
	}
	return targets
}

// linkGraph is the raw note graph every share page starts from: one node per
// note (index = position in the document list) followed by one per distinct
// unresolved target, and the deduplicated undirected edges between them.
type linkGraph struct {
	idx     *index
	missing int
	edges   [][2]int
	degree  []int
}

func buildLinkGraph(documents []Document) linkGraph {
	idx := newIndex(documents)

	// Node indices: every note first, in the order it was listed, then one node
	// per distinct unresolved target, in the order first seen.
	position := make(map[string]int, len(documents))
	for i := range idx.notes {
		position[idx.notes[i].ID] = i
	}
	missing := make(map[string]int)
	graph := linkGraph{idx: idx, edges: [][2]int{}}

	seen := make(map[[2]int]bool)
	degree := make([]int, len(idx.notes))
	var missingDegree []int

	for i := range idx.notes {
		for _, target := range references(idx.notes[i].Content) {
			to := -1
			if note, _ := idx.resolve(target); note != nil {
				to = position[note.ID]
			} else {
				key := normalizeName(target)
				if at, ok := missing[key]; ok {
					to = len(idx.notes) + at
				} else {
					missing[key] = len(missingDegree)
					to = len(idx.notes) + len(missingDegree)
					missingDegree = append(missingDegree, 0)
				}
			}
			if to == i {
				continue // a note linking to itself draws no edge
			}
			edge := [2]int{i, to}
			if edge[0] > edge[1] {
				edge = [2]int{to, i}
			}
			if seen[edge] {
				continue
			}
			seen[edge] = true
			graph.edges = append(graph.edges, edge)
			for _, end := range edge {
				if end < len(degree) {
					degree[end]++
				} else {
					missingDegree[end-len(degree)]++
				}
			}
		}
	}
	graph.missing = len(missingDegree)
	graph.degree = append(append([]int{}, degree...), missingDegree...)
	return graph
}

// buildShape reduces the whole note set to the anonymous graph above.
func buildShape(documents []Document) shape {
	graph := buildLinkGraph(documents)
	return dropOrphans(shape{Notes: len(graph.idx.notes), Missing: graph.missing, Edges: graph.edges}, graph.degree)
}

// dropOrphans removes unlinked nodes and renumbers the edges, matching the
// desktop graph's default (`orphans: false`), which hides them too.
func dropOrphans(input shape, degree []int) shape {
	renumbered := make([]int, len(degree))
	result := shape{Edges: [][2]int{}}
	for i, count := range degree {
		if count == 0 {
			renumbered[i] = -1
			continue
		}
		if i < input.Notes {
			renumbered[i] = result.Notes
			result.Notes++
		} else {
			renumbered[i] = -1 // filled in below, once every note has a number
		}
	}
	for i := input.Notes; i < len(degree); i++ {
		if degree[i] > 0 {
			renumbered[i] = result.Notes + result.Missing
			result.Missing++
		}
	}
	for _, edge := range input.Edges {
		result.Edges = append(result.Edges, [2]int{renumbered[edge[0]], renumbered[edge[1]]})
	}
	return result
}
