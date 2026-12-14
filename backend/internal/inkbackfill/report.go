package inkbackfill

import (
	"fmt"
	"io"
	"strings"
)

// WritePlan prints, per notebook and page, what a run would insert (or did, with apply).
func WritePlan(w io.Writer, plans []Plan, apply bool) {
	verb := "would insert"
	if apply {
		verb = "inserting"
	}
	for _, plan := range plans {
		p := plan.Package
		fmt.Fprintf(w, "notebook %s  %q  (from %s)\n", p.Meta.NotebookID, p.Meta.Title, p.Meta.Source)
		fmt.Fprintf(w, "  action: %s\n", plan.Action)
		if plan.Existing != nil && plan.Action != SkipUnchanged {
			fmt.Fprintf(w, "  on the server: revision %d, %d pages, manifest %s\n", plan.Existing.Revision, plan.Existing.PageCount, short(plan.Existing.ManifestHash))
		}
		for i, e := range p.Pages {
			if e.File == nil {
				fmt.Fprintf(w, "  page %d  %s  empty page (no file)\n", i+1, e.ID)
				continue
			}
			fmt.Fprintf(w, "  page %d  %s  strokes %d  pictures %d  %d bytes  sha256 %s\n", i+1, e.ID, e.Strokes, e.Images, e.File.Size, short(e.File.Hash))
		}
		var assetBytes int64
		for _, a := range p.Assets {
			assetBytes += a.Size
			fmt.Fprintf(w, "  asset  %s  %d bytes\n", short(a.Hash), a.Size)
		}
		fmt.Fprintf(w, "  manifest  %d bytes  sha256 %s\n", p.Manifest.Size, short(p.Manifest.Hash))
		if p.LeftOut > 0 {
			fmt.Fprintf(w, "  LEFT OUT at conversion: %d record(s) of the Goodnotes file are not in this notebook (bytes kept in %s.unknown-records.json, not uploaded)\n", p.LeftOut, strings.TrimSuffix(p.Meta.Package, ".inkbook"))
		}
		if plan.Writes() {
			fmt.Fprintf(w, "  %s: 1 notebook row, %d pages (%d with a file), %d strokes, %d assets, %d objects, %d bytes\n", verb, len(p.Pages), len(p.PageFiles), p.Strokes(), len(p.Assets), len(plan.Blobs), p.Bytes())
		}
	}
}

// WriteSummary prints the totals, and (after an apply) the results.
func WriteSummary(w io.Writer, plans []Plan, results []Result, apply bool) (failed int) {
	for _, r := range results {
		if r.Err != nil {
			failed++
			fmt.Fprintf(w, "FAILED %s %q: %v\n", r.Plan.Package.Meta.NotebookID, r.Plan.Package.Meta.Title, r.Err)
		} else if r.Plan.Writes() {
			fmt.Fprintf(w, "stored  %s %q: %d objects uploaded, row at revision %d\n", r.Plan.Package.Meta.NotebookID, r.Plan.Package.Meta.Title, r.Uploaded, r.Revision)
		}
	}
	counts := Summary(plans)
	fmt.Fprintf(w, "%d notebook(s):", len(plans))
	for _, a := range SortedActions(counts) {
		fmt.Fprintf(w, " %s %d;", a, counts[a])
	}
	fmt.Fprintln(w)
	if !apply {
		fmt.Fprintln(w, "DRY RUN: nothing was written. Run again with --apply to write.")
	}
	return failed
}

func short(h string) string {
	if len(h) > 12 {
		return h[:12]
	}
	return h
}
