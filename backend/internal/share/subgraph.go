package share

import "strings"

// The subgraph link (WAB-251) is the web twin of the desktop's local graph:
// "Copy link" on a graph node points at the notes around that one note. Unlike
// the whole-vault graph it can name things, because its focus is a PUBLISHED
// note — the route 404s otherwise, with the same page an unknown id gets, so a
// link is never a probe for which uuids exist. Only public notes get a label
// and a link to their own page; a private neighbour and an unresolved target
// are drawn as anonymous dots, exactly as anonymous as the whole graph draws
// them. No private title, id or link text reaches the browser.

// SubgraphPath is the share route for one note's local graph. The desktop
// "Copy link" action on a graph node builds the same path.
func SubgraphPath(id string) string { return GraphPath + "/" + id }

// SubgraphURL is the full link the desktop app copies to the clipboard.
func SubgraphURL(base, id string) string { return strings.TrimSuffix(base, "/") + SubgraphPath(id) }

const (
	// DefaultSubgraphDepth mirrors the desktop local graph's Depth default.
	DefaultSubgraphDepth = 1
	// MaxSubgraphDepth is the desktop Depth slider's ceiling.
	MaxSubgraphDepth = 5
)

// ClampSubgraphDepth folds any requested depth into the desktop slider's range.
func ClampSubgraphDepth(depth int) int {
	if depth < 1 {
		return DefaultSubgraphDepth
	}
	if depth > MaxSubgraphDepth {
		return MaxSubgraphDepth
	}
	return depth
}

type localNode struct {
	// Label and Href are set for public notes only.
	Label string `json:"label,omitempty"`
	Href  string `json:"href,omitempty"`
	// Missing marks a link target no note answers to (drawn dimmer).
	Missing bool `json:"missing,omitempty"`
}

// localShape is the payload for one note's subgraph page: the nodes within
// Depth links of Focus and the edges between them.
type localShape struct {
	Focus int         `json:"focus"`
	Depth int         `json:"depth"`
	Nodes []localNode `json:"nodes"`
	Edges [][2]int    `json:"edges"`
}

// buildSubgraph cuts the local graph around focusID out of the whole note
// graph, mirroring tui/src/engine/graph/model.ts `buildGraph` with a focus at the
// local-graph defaults (incoming and outgoing links followed, neighbour links
// hidden): a node is kept when it sits within depth links of the focus, an
// edge when both ends are kept and it was walked getting there — that is, one
// of its ends is closer than depth. The focus is kept even with no links, as
// the desktop keeps it. Returns false when focusID is not a listed note.
func buildSubgraph(documents []Document, focusID string, depth int) (localShape, bool) {
	graph := buildLinkGraph(documents)
	focus := -1
	for i := range graph.idx.notes {
		if graph.idx.notes[i].ID == focusID {
			focus = i
			break
		}
	}
	if focus < 0 {
		return localShape{}, false
	}
	depth = ClampSubgraphDepth(depth)

	total := len(graph.idx.notes) + graph.missing
	adjacent := make([][]int, total)
	for _, edge := range graph.edges {
		adjacent[edge[0]] = append(adjacent[edge[0]], edge[1])
		adjacent[edge[1]] = append(adjacent[edge[1]], edge[0])
	}

	// Breadth-first walk from the focus, recording each node's distance.
	distance := make([]int, total)
	for i := range distance {
		distance[i] = -1
	}
	distance[focus] = 0
	frontier := []int{focus}
	for step := 0; step < depth && len(frontier) > 0; step++ {
		var next []int
		for _, at := range frontier {
			for _, to := range adjacent[at] {
				if distance[to] < 0 {
					distance[to] = step + 1
					next = append(next, to)
				}
			}
		}
		frontier = next
	}

	// Renumber the kept nodes in their original order, focus included.
	renumbered := make([]int, total)
	result := localShape{Depth: depth, Nodes: []localNode{}, Edges: [][2]int{}}
	for i := 0; i < total; i++ {
		if distance[i] < 0 {
			renumbered[i] = -1
			continue
		}
		renumbered[i] = len(result.Nodes)
		node := localNode{Missing: i >= len(graph.idx.notes)}
		if i < len(graph.idx.notes) && graph.idx.notes[i].IsPublic {
			node.Label = graph.idx.notes[i].Title
			node.Href = NotePath(graph.idx.notes[i].ID)
		}
		result.Nodes = append(result.Nodes, node)
	}
	result.Focus = renumbered[focus]
	for _, edge := range graph.edges {
		a, b := renumbered[edge[0]], renumbered[edge[1]]
		if a < 0 || b < 0 {
			continue
		}
		if distance[edge[0]] >= depth && distance[edge[1]] >= depth {
			continue // a link between two outermost nodes was never walked
		}
		result.Edges = append(result.Edges, [2]int{a, b})
	}
	return result, true
}
