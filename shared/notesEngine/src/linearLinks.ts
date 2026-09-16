// WAB-217 → WAB-231: Linear links are one entry of the app-link registry in
// `appLinks.ts`. This module only keeps the Linear-specific names callers
// already import (`lib/linearIssues.ts`, the editor registrations).
export type { LinearIssue, LinearIssueRef, LinearIssueResolver, AppLinkOptions as LinearLinkOptions } from './appLinks'
export { parseLinearIssueUrl, formatLinearIssueLink, appLinkExtension as linearLinkExtension } from './appLinks'
