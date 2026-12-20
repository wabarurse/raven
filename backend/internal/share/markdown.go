package share

import (
	"html"
	"regexp"
	"strconv"
	"strings"
)

// The share page renders the same markdown dialect the desktop app writes, so
// the two stay recognisably the same document. This is a port of
// `markdownToHtml` in the deleted Svelte UI's src/lib/exportNotePdf.ts — keep the
// two in step when the note syntax grows. The one deliberate difference is
// math: the desktop exporter borrows the editor's parser to emit MathML, which
// needs a DOM, so here `$x$` renders as the literal formula in a code span.

const maxEmbedDepth = 4

var (
	// Everything the block pass must not look inside: fenced code, inline code,
	// and `%%comments%%`, which are dropped. Mirrors the exporter's clean pass.
	literalRe = regexp.MustCompile("(?s)(?:```[^\\n]*\\n.*?\\n```|~~~[^\\n]*\\n.*?\\n~~~|`+[^`]*`+|%%.*?%%|%%.*)")

	fenceRe       = regexp.MustCompile("^```")
	wikiEmbedRe   = regexp.MustCompile(`^!\[\[([^\]]+)\]\]$`)
	calloutHeadRe = regexp.MustCompile(`^>\s*\[!([\w-]+)\][+-]?\s*(.*)$`)
	calloutRe     = regexp.MustCompile(`^>\s*\[!([\w-]+)\]`)
	quoteRe       = regexp.MustCompile(`^>\s?`)
	footnoteDefRe = regexp.MustCompile(`^\[\^([\w-]+)\]:\s*(.*)$`)
	headingLineRe = regexp.MustCompile(`^(#{1,6})\s+(.*)$`)
	hrRe          = regexp.MustCompile(`^\s*([-*_])(\s*[-*_]){2,}\s*$`)
	bulletRe      = regexp.MustCompile(`^\s*[-*+]\s+`)
	taskRe        = regexp.MustCompile(`^\[([ xX])\]\s+(.*)$`)
	orderedRe     = regexp.MustCompile(`^\s*\d+\.\s+`)
	tableRowRe    = regexp.MustCompile(`^\s*\|.*\|\s*$`)
	tableRuleRe   = regexp.MustCompile(`^\s*\|(\s*:?-+:?\s*\|)+\s*$`)

	codeOrMathRe = regexp.MustCompile("(`[^`]+`|\\$[^$\\n]+\\$)")
	// The title is matched after escaping, where html.EscapeString wrote `&#34;`.
	imageRe       = regexp.MustCompile(`!\[([^\]]*)\]\(([^)\s]+)(?:\s+(?:&#34;|&quot;)(.*?)(?:&#34;|&quot;))?\)`)
	linkRe        = regexp.MustCompile(`\[([^\]]+)\]\(([^)\s]+)\)`)
	strongRe      = regexp.MustCompile(`\*\*([^*]+)\*\*`)
	strikeRe      = regexp.MustCompile(`~~([^~]+)~~`)
	markRe        = regexp.MustCompile(`==([^=]+)==`)
	wikiRe        = regexp.MustCompile(`(!?)\[\[([^\]|]+)(?:\|([^\]]*))?\]\]`)
	footnoteRefRe = regexp.MustCompile(`\[\^([\w-]+)\]`)
	emStarRe      = regexp.MustCompile(`\*([^*\n]+)\*`)
	// Go's RE2 has no lookahead, so the trailing boundary is captured and
	// re-emitted instead of being asserted.
	emUnderRe = regexp.MustCompile(`(^|[^\w])_([^_\n]+)_([^\w]|$)`)

	sizeSuffixRe = regexp.MustCompile(`^\s*(\d+)(?:x(\d+))?\s*$`)
	videoNameRe  = regexp.MustCompile(`(?i)\.(mp4|m4v|mov|webm|ogv)($|[?#])`)
	pdfNameRe    = regexp.MustCompile(`(?i)\.pdf($|#)`)
	fileTargetRe = regexp.MustCompile(`^file:([\w-]+)(#.*)?$`)
	minioFileRe  = regexp.MustCompile(`(?i)/files/([0-9a-f-]{36})/(original\.[a-z0-9]+|thumbnail\.png)`)
	proxyFileRe  = regexp.MustCompile(`(?i)/(?:api/)?files/([0-9a-f-]{36})/(content|thumbnail)`)
)

// renderer turns one note's markdown into the HTML body of its share page.
type renderer struct {
	idx *index
	// base is the externally reachable API origin, used for attachment URLs.
	base string
}

func escape(text string) string {
	return html.EscapeString(text)
}

// PublicFilesPath is where a shared page finds its attachments: the public
// door's /files/<id>/content|thumbnail (served only for files a public note
// references), never /api, which the public door does not have.
const PublicFilesPath = "/files/"

// fileURL rewrites an attachment reference — a `file:<id>` wikilink target, a
// legacy presigned MinIO URL or a relative proxy path — onto this server's
// stable public /files route. Mirrors the former TypeScript notes engine's fileUrls.ts.
func (r *renderer) fileURL(raw string) string {
	if raw == "" {
		return raw
	}
	if m := fileTargetRe.FindStringSubmatch(raw); m != nil {
		return r.base + PublicFilesPath + m[1] + "/content" + m[2]
	}
	if m := minioFileRe.FindStringSubmatch(raw); m != nil {
		if strings.HasPrefix(strings.ToLower(m[2]), "thumbnail") {
			return r.base + PublicFilesPath + m[1] + "/thumbnail"
		}
		return r.base + PublicFilesPath + m[1] + "/content"
	}
	if m := proxyFileRe.FindStringSubmatch(raw); m != nil {
		if strings.EqualFold(m[2], "thumbnail") {
			return r.base + PublicFilesPath + m[1] + "/thumbnail"
		}
		return r.base + PublicFilesPath + m[1] + "/content"
	}
	return raw
}

type embedAlt struct {
	label         string
	width, height string
}

// parseEmbedAlt splits Obsidian's `label|WxH` display size out of an alt text.
// Port of tui/src/engine/embedSize.ts.
func parseEmbedAlt(alt string) embedAlt {
	pipe := strings.LastIndex(alt, "|")
	if pipe < 0 {
		return embedAlt{label: alt}
	}
	m := sizeSuffixRe.FindStringSubmatch(alt[pipe+1:])
	if m == nil {
		return embedAlt{label: alt}
	}
	width, _ := strconv.Atoi(m[1])
	if width <= 0 {
		return embedAlt{label: alt}
	}
	if m[2] != "" {
		height, _ := strconv.Atoi(m[2])
		if height <= 0 {
			return embedAlt{label: alt}
		}
		return embedAlt{label: strings.TrimRight(alt[:pipe], " \t"), width: m[1], height: m[2]}
	}
	return embedAlt{label: strings.TrimRight(alt[:pipe], " \t"), width: m[1]}
}

func sizeAttrs(alt embedAlt) string {
	out := ""
	if alt.width != "" {
		out += ` width="` + alt.width + `"`
	}
	if alt.height != "" {
		out += ` height="` + alt.height + `"`
	}
	return out
}

// imageHTML renders one embed. A PDF cannot be rasterised here the way the PDF
// export does it in a browser, so it degrades to a link to the original file.
func (r *renderer) imageHTML(rawAlt, url, title string) string {
	alt := parseEmbedAlt(rawAlt)
	href := r.fileURL(url)
	if title == "video" || videoNameRe.MatchString(alt.label) || videoNameRe.MatchString(url) {
		return `<video controls playsinline preload="metadata" aria-label="` + alt.label + `" src="` + href + `"` + sizeAttrs(alt) + `></video>`
	}
	if strings.HasPrefix(title, "open:") || pdfNameRe.MatchString(alt.label) || pdfNameRe.MatchString(url) {
		if strings.HasPrefix(title, "open:") {
			href = r.fileURL(strings.TrimPrefix(title, "open:"))
		}
		return `<a class="note-attachment" href="` + href + `">` + alt.label + `</a>`
	}
	return `<img alt="` + alt.label + `" src="` + href + `"` + sizeAttrs(alt) + ` />`
}

// wikiHTML renders `[[target]]`, `[[target|alias]]` and their `!` embed forms
// when they appear inline. A note link points at that note's own share page; a
// name no single note answers to stays unresolved text, as it does in the app.
func (r *renderer) wikiHTML(bang, target, alias string) string {
	label := alias
	if label == "" {
		label = target
	}
	if fileTargetRe.MatchString(target) {
		href := r.fileURL(target)
		if bang == "!" && !pdfNameRe.MatchString(label) {
			return r.imageHTML(label, target, "")
		}
		return `<a class="note-attachment" href="` + href + `">` + label + `</a>`
	}
	if note, _ := r.idx.resolve(target); note != nil {
		return `<a class="note-reference" href="` + NotePath(note.ID) + `">` + label + `</a>`
	}
	return `<span class="note-reference is-unresolved">` + label + `</span>`
}

// renderEmphasis applies the inline rules to a segment that holds no code.
func (r *renderer) renderEmphasis(segment string) string {
	s := escape(segment)
	s = replaceAll(imageRe, s, func(m []string) string { return r.imageHTML(m[1], m[2], m[3]) })
	s = replaceAll(linkRe, s, func(m []string) string {
		return `<a href="` + r.fileURL(m[2]) + `">` + m[1] + `</a>`
	})
	s = strongRe.ReplaceAllString(s, "<strong>$1</strong>")
	s = strikeRe.ReplaceAllString(s, "<del>$1</del>")
	s = markRe.ReplaceAllString(s, "<mark>$1</mark>")
	s = replaceAll(wikiRe, s, func(m []string) string { return r.wikiHTML(m[1], m[2], m[3]) })
	s = footnoteRefRe.ReplaceAllString(s, `<sup><a href="#fn-$1">$1</a></sup>`)
	s = emStarRe.ReplaceAllString(s, "<em>$1</em>")
	s = emUnderRe.ReplaceAllString(s, "$1<em>$2</em>$3")
	return s
}

// replaceAll is ReplaceAllStringFunc with the submatches already split out.
func replaceAll(re *regexp.Regexp, s string, fn func(m []string) string) string {
	return re.ReplaceAllStringFunc(s, func(match string) string {
		return fn(re.FindStringSubmatch(match))
	})
}

// renderInline splits a line into code/math spans and prose so no emphasis
// rule can reach inside code.
func (r *renderer) renderInline(text string) string {
	var out strings.Builder
	last := 0
	for _, loc := range codeOrMathRe.FindAllStringIndex(text, -1) {
		out.WriteString(r.renderEmphasis(text[last:loc[0]]))
		part := text[loc[0]:loc[1]]
		out.WriteString(`<code>` + escape(part[1:len(part)-1]) + `</code>`)
		last = loc[1]
	}
	out.WriteString(r.renderEmphasis(text[last:]))
	return out.String()
}

func (r *renderer) renderLines(lines []string) string {
	rendered := make([]string, len(lines))
	for i, line := range lines {
		rendered[i] = r.renderInline(line)
	}
	return strings.Join(rendered, "<br />")
}

// stripLiterals drops `%%comments%%` without touching code spans or fences.
func stripLiterals(md string) string {
	return literalRe.ReplaceAllStringFunc(md, func(part string) string {
		if strings.HasPrefix(part, "%%") {
			return ""
		}
		return part
	})
}

// render converts a note body to HTML. trail carries the ids already embedded
// above this point so a cycle of `![[embeds]]` cannot recurse forever.
func (r *renderer) render(md, sourceID string, trail []string) string {
	lines := strings.Split(strings.ReplaceAll(stripLiterals(md), "\r\n", "\n"), "\n")
	var out []string
	var paragraph []string

	flush := func() {
		if len(paragraph) > 0 {
			out = append(out, "<p>"+r.renderLines(paragraph)+"</p>")
			paragraph = nil
		}
	}

	for i := 0; i < len(lines); {
		line := lines[i]

		if fenceRe.MatchString(line) {
			flush()
			var code []string
			i++
			for i < len(lines) && !fenceRe.MatchString(lines[i]) {
				code = append(code, lines[i])
				i++
			}
			i++ // consume the closing fence
			out = append(out, "<pre><code>"+escape(strings.Join(code, "\n"))+"</code></pre>")
			continue
		}

		if embed := wikiEmbedRe.FindStringSubmatch(strings.TrimSpace(line)); embed != nil {
			flush()
			out = append(out, r.renderEmbed(embed[1], sourceID, trail))
			i++
			continue
		}

		if calloutRe.MatchString(line) {
			flush()
			head := calloutHeadRe.FindStringSubmatch(line)
			label := head[2]
			if label == "" {
				label = head[1]
			}
			var quote []string
			i++
			for i < len(lines) && strings.HasPrefix(lines[i], ">") {
				quote = append(quote, quoteRe.ReplaceAllString(lines[i], ""))
				i++
			}
			out = append(out, `<aside class="callout"><strong>`+escape(label)+"</strong>"+
				r.render(strings.Join(quote, "\n"), sourceID, trail)+"</aside>")
			continue
		}

		if strings.TrimSpace(line) == "$$" {
			flush()
			var math []string
			i++
			for i < len(lines) && strings.TrimSpace(lines[i]) != "$$" {
				math = append(math, lines[i])
				i++
			}
			i++
			out = append(out, `<pre class="math"><code>`+escape(strings.Join(math, "\n"))+"</code></pre>")
			continue
		}

		if footnote := footnoteDefRe.FindStringSubmatch(line); footnote != nil {
			flush()
			out = append(out, `<p class="footnote" id="fn-`+escape(footnote[1])+`"><sup>`+
				escape(footnote[1])+"</sup> "+r.renderInline(footnote[2])+"</p>")
			i++
			continue
		}

		if table, next := r.renderTable(lines, i); table != "" {
			flush()
			out = append(out, table)
			i = next
			continue
		}

		if strings.TrimSpace(line) == "" {
			flush()
			i++
			continue
		}

		if heading := headingLineRe.FindStringSubmatch(line); heading != nil {
			flush()
			level := strconv.Itoa(len(heading[1]))
			out = append(out, "<h"+level+">"+r.renderInline(strings.TrimSpace(heading[2]))+"</h"+level+">")
			i++
			continue
		}

		if hrRe.MatchString(line) {
			flush()
			out = append(out, "<hr />")
			i++
			continue
		}

		if quoteRe.MatchString(line) {
			flush()
			var quote []string
			for i < len(lines) && quoteRe.MatchString(lines[i]) {
				quote = append(quote, quoteRe.ReplaceAllString(lines[i], ""))
				i++
			}
			out = append(out, "<blockquote>"+r.renderLines(quote)+"</blockquote>")
			continue
		}

		if bulletRe.MatchString(line) {
			flush()
			var items []string
			for i < len(lines) && bulletRe.MatchString(lines[i]) {
				body := bulletRe.ReplaceAllString(lines[i], "")
				if task := taskRe.FindStringSubmatch(body); task != nil {
					checked := ""
					if strings.EqualFold(task[1], "x") {
						checked = " checked"
					}
					items = append(items, `<li class="task"><input type="checkbox" disabled`+checked+" /> "+r.renderInline(task[2])+"</li>")
				} else {
					items = append(items, "<li>"+r.renderInline(body)+"</li>")
				}
				i++
			}
			out = append(out, "<ul>"+strings.Join(items, "")+"</ul>")
			continue
		}

		if orderedRe.MatchString(line) {
			flush()
			var items []string
			for i < len(lines) && orderedRe.MatchString(lines[i]) {
				items = append(items, "<li>"+r.renderInline(orderedRe.ReplaceAllString(lines[i], ""))+"</li>")
				i++
			}
			out = append(out, "<ol>"+strings.Join(items, "")+"</ol>")
			continue
		}

		paragraph = append(paragraph, strings.TrimSpace(line))
		i++
	}

	flush()
	return strings.Join(out, "\n")
}

// renderEmbed inlines a `![[note]]` transclusion, refusing to re-enter a note
// that is already on the embed trail.
func (r *renderer) renderEmbed(target, sourceID string, trail []string) string {
	fileTarget, alias, _ := strings.Cut(target, "|")
	if fileTargetRe.MatchString(fileTarget) {
		return "<p>" + r.wikiHTML("!", escape(fileTarget), escape(alias)) + "</p>"
	}
	note, section := r.idx.resolve(target)
	if note == nil {
		return "<p>" + escape("note not found or title is ambiguous.") + "</p>"
	}
	for _, id := range trail {
		if id == note.ID {
			return "<p>" + escape("circular note embed: "+note.Title) + "</p>"
		}
	}
	if len(trail) >= maxEmbedDepth {
		return "<p>" + escape("circular note embed: "+note.Title) + "</p>"
	}
	content, ok := r.idx.sectionContent(note, section)
	if !ok {
		return "<p>" + escape("section not found.") + "</p>"
	}
	return `<section class="note-embed"><strong>` + escape(note.Title) + "</strong>" +
		r.render(content, note.ID, append(append([]string{}, trail...), note.ID)) + "</section>"
}

// renderTable consumes a GitHub-style pipe table starting at lines[start] and
// returns its HTML plus the index of the first line after it.
func (r *renderer) renderTable(lines []string, start int) (string, int) {
	if start+1 >= len(lines) || !tableRowRe.MatchString(lines[start]) || !tableRuleRe.MatchString(lines[start+1]) {
		return "", start
	}
	align := make([]string, 0)
	for _, cell := range splitRow(lines[start+1]) {
		cell = strings.TrimSpace(cell)
		switch {
		case strings.HasPrefix(cell, ":") && strings.HasSuffix(cell, ":"):
			align = append(align, "center")
		case strings.HasSuffix(cell, ":"):
			align = append(align, "right")
		default:
			align = append(align, "left")
		}
	}

	var rows [][]string
	rows = append(rows, splitRow(lines[start]))
	i := start + 2
	for i < len(lines) && tableRowRe.MatchString(lines[i]) {
		rows = append(rows, splitRow(lines[i]))
		i++
	}

	var out strings.Builder
	out.WriteString("<table>")
	for rowIndex, row := range rows {
		out.WriteString("<tr>")
		tag := "td"
		if rowIndex == 0 {
			tag = "th"
		}
		for cellIndex, cell := range row {
			side := "left"
			if cellIndex < len(align) {
				side = align[cellIndex]
			}
			out.WriteString("<" + tag + ` style="text-align:` + side + `">` + r.renderInline(strings.TrimSpace(cell)) + "</" + tag + ">")
		}
		out.WriteString("</tr>")
	}
	out.WriteString("</table>")
	return out.String(), i
}

func splitRow(line string) []string {
	trimmed := strings.TrimSpace(line)
	trimmed = strings.TrimSuffix(strings.TrimPrefix(trimmed, "|"), "|")
	cells := strings.Split(trimmed, "|")
	for i, cell := range cells {
		cells[i] = strings.TrimSpace(cell)
	}
	return cells
}
