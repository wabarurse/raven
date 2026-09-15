// WAB-217: resolve a pasted Linear issue through the accounts connected in
// Settings (`GET /api/connections/linear/issues/{identifier}?workspace=…`).
import { apiFetch } from '@notes-engine/apiFetch'
import type { LinearIssue, LinearIssueRef } from '@notes-engine/linearLinks'

export function resolveLinearIssue(baseUrl: string, ref: LinearIssueRef): Promise<LinearIssue> {
  return apiFetch<LinearIssue>(
    baseUrl,
    `/api/connections/linear/issues/${encodeURIComponent(ref.identifier)}?workspace=${encodeURIComponent(ref.workspace)}`,
  )
}
