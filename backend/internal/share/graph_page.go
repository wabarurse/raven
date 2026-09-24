package share

import (
	_ "embed"
	"encoding/json"
	"strings"
)

//go:embed assets/graph.js
var graphScript string

// GraphPath is the share route for the anonymous graph. The desktop
// "Copy link" action in the graph header builds the same path.
const GraphPath = "/share/graph"

// GraphURL is the full link the desktop app copies to the clipboard.
func GraphURL(base string) string { return strings.TrimSuffix(base, "/") + GraphPath }

// graphCSS keeps the page on the desktop graph screen's chrome: the same
// navigation bar and status footer as a shared note, over the graph canvas's
// own #1e1e1e background.
const graphCSS = `
html, body { height: 100%; }
body { display: flex; flex-direction: column; overflow: hidden; }
.graph-canvas { position: relative; flex: 1; min-height: 0; }
#graph { display: block; width: 100%; height: 100%; touch-action: none; cursor: grab; }
.graph-note { position: absolute; left: 14px; bottom: 12px; max-width: min(420px, calc(100% - 28px)); font-size: 11px; line-height: 1.6; color: var(--workspace-muted); pointer-events: none; }
.graph-empty[hidden] { display: none; }
.graph-empty { position: absolute; inset: 0; display: flex; align-items: center; justify-content: center; color: var(--workspace-muted); font-size: 13px; }
.graph-button { flex-shrink: 0; border: 1px solid var(--workspace-border); border-radius: 4px; padding: 1px 7px; background: transparent; color: var(--workspace-muted); font: inherit; font-size: 12px; cursor: pointer; }
.graph-button:hover { color: var(--workspace-text); }
`

// renderGraphPage builds the whole HTML document for the anonymous graph. The
// shape is inlined rather than fetched so the page needs no second request and
// exposes no JSON endpoint of its own.
func renderGraphPage(documents []Document) string {
	payload, err := json.Marshal(buildShape(documents))
	if err != nil {
		payload = []byte(`{"notes":0,"missing":0,"edges":[]}`)
	}
	return renderGraphShell(graphShell{
		title:      "Graph",
		breadcrumb: "Graph view",
		note:       "Names are hidden — this is the shape of the notes and the links between them.",
		payload:    payload,
	})
}

// renderSubgraphPage builds the page for one published note's local graph
// (WAB-251). The caller has already checked the focus note is public.
func renderSubgraphPage(documents []Document, focusID string, depth int) string {
	local, ok := buildSubgraph(documents, focusID, depth)
	payload, err := json.Marshal(local)
	if !ok || err != nil {
		payload = []byte(`{"focus":0,"depth":1,"nodes":[],"edges":[]}`)
	}
	title := "Graph"
	if focus := newIndex(documents).byID[focusID]; focus != nil {
		title = focus.Title
	}
	return renderGraphShell(graphShell{
		title:      title + " · Graph",
		breadcrumb: "Local graph · " + title,
		note:       "Only public notes are named — a private note or an unresolved link is an unnamed dot. Click a name to open that note.",
		payload:    payload,
	})
}

type graphShell struct {
	title, breadcrumb, note string
	payload                 []byte
}

func renderGraphShell(shell graphShell) string {
	var page strings.Builder
	page.WriteString("<!doctype html>\n<html lang=\"en\">\n<head>\n")
	page.WriteString(`<meta charset="utf-8" />`)
	page.WriteString(`<meta name="viewport" content="width=device-width, initial-scale=1" />`)
	page.WriteString(`<meta name="robots" content="noindex, nofollow" />`)
	page.WriteString("<title>" + escape(shell.title) + "</title>")
	page.WriteString("<style>" + pageCSS + graphCSS + "</style>\n</head>\n<body>\n")
	page.WriteString(`<div class="share-navigation"><span class="share-badge">Read-only</span>` +
		`<span class="share-breadcrumb">` + escape(shell.breadcrumb) + `</span>` +
		`<button type="button" id="graph-recenter" class="graph-button">Recenter</button>` +
		`<span class="share-badge">TwoZero</span></div>`)
	page.WriteString(`<div class="graph-canvas"><canvas id="graph"></canvas>` +
		`<p class="graph-empty" id="graph-empty" hidden>No linked notes yet.</p>` +
		`<p class="graph-note">` + escape(shell.note) + `</p></div>`)
	page.WriteString(`<footer class="share-status"><span id="graph-status"></span></footer>`)
	// The payload is JSON built by encoding/json, so the only sequence that can
	// break out of the script element is `</`; escaping it keeps the literal safe.
	page.WriteString("<script>window.__TWOZERO_GRAPH__ = " +
		strings.ReplaceAll(string(shell.payload), "</", `<\/`) + "</script>")
	page.WriteString("<script>" + strings.ReplaceAll(graphScript, "</script", `<\/script`) + "</script>")
	page.WriteString("\n</body>\n</html>")
	return page.String()
}
