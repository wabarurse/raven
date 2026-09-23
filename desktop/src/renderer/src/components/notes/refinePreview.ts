// WAB-248: the one line the "Refined" bar shows when something may have gone
// missing. (The streaming preview and its theme lived here until the refine
// animation moved into the editor itself — see refineHighlight.ts.)
import { REFINE_MIN_COVERAGE, type RefineReport } from '@notes-engine/refine'

/** One line for the review bar: what changed and whether anything went missing. */
export function refineSummary(report: RefineReport): string {
  const kept = Math.round(report.coverage * 100)
  if (report.missing.length) return `${report.missing.length} item${report.missing.length === 1 ? '' : 's'} may be missing: ${report.missing.slice(0, 3).join(', ')}${report.missing.length > 3 ? '…' : ''}`
  return report.coverage >= REFINE_MIN_COVERAGE ? 'Organized · spelling fixed · links and numbers kept' : `Only ${kept}% of the original wording is left — check nothing important was lost`
}
