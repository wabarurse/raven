export type AppLinkId = "notion" | "slack" | "linear" | "github";

export const APP_LINK_IDS: readonly AppLinkId[] = ["notion", "slack", "linear", "github"];

export function appLinkName(id: AppLinkId): string {
  return id === "notion" ? "Notion" : id === "slack" ? "Slack" : id === "linear" ? "Linear" : "GitHub";
}

export type LinearIssue = { workspace: string; identifier: string };

export type AppLinkMatch = { app: AppLinkId; label: string; url: string; kind: string | null; linear: LinearIssue | null };

type Matched = { label: string; kind: string | null; linear: LinearIssue | null } | null;

function label(text: string): Matched {
  return { label: text, kind: null, linear: null };
}

function hostIs(host: string, ...domains: string[]): boolean {
  return domains.some((d) => host === d || host.endsWith(`.${d}`));
}

function segments(url: URL): string[] {
  return url.pathname.split("/").filter((p) => p !== "");
}

const LINEAR_ISSUE = /^([A-Za-z][A-Za-z0-9]*-\d+)$/;
const NOTION_PAGE = /^(?:(.*?)-)?[0-9a-f]{32}$/i;
const SLACK_CHANNEL = /^[CDG][A-Z0-9]{6,}$/i;

function notionTitle(slug: string | undefined): string | null {
  if (slug === undefined || slug === "") {
    return null;
  }
  const m = NOTION_PAGE.exec(slug);
  if (m === null) {
    return null;
  }
  const raw = m[1] ?? "";
  let title: string;
  try {
    title = decodeURIComponent(raw);
  } catch {
    title = raw;
  }
  title = title.replace(/[-_]+/g, " ").replace(/\s+/g, " ").trim();
  return title === "" ? null : title;
}

function notion(url: URL): Matched {
  if (!hostIs(url.host, "notion.com", "notion.so", "notion.site")) {
    return null;
  }
  const parts = segments(url);
  return parts.length > 0 ? label(notionTitle(parts[parts.length - 1]) ?? "Notion") : null;
}

function slack(url: URL): Matched {
  if (!url.host.endsWith(".slack.com") || /^(api|slack-files|status|a)\.slack\.com$/.test(url.host)) {
    return null;
  }
  const parts = segments(url);
  const p0 = parts[0] ?? "";
  const p1 = parts[1] ?? "";
  const p2 = parts[2] ?? "";
  if (url.host === "app.slack.com") {
    if (p0 !== "client" || p1 === "") {
      return null;
    }
    return label(p2 !== "" && SLACK_CHANNEL.test(p2) ? `#${p2}` : "Slack");
  }
  if (p0 === "archives" && p1 !== "") {
    return label(`#${p1}`);
  }
  if ((p0 === "docs" || p0 === "canvas") && p1 !== "") {
    return label("Slack");
  }
  return null;
}

function linear(url: URL): Matched {
  if (url.host !== "linear.app") {
    return null;
  }
  const parts = segments(url);
  const at = parts[0] === "issue" ? 0 : parts[1] === "issue" ? 1 : -1;
  if (at < 0) {
    return null;
  }
  const workspace = at === 1 ? (parts[0] ?? "") : "";
  const id = parts[at + 1];
  if (id === undefined || id === "" || !LINEAR_ISSUE.test(id)) {
    return null;
  }
  if (workspace !== "" && !/^[A-Za-z0-9][A-Za-z0-9_-]*$/.test(workspace)) {
    return null;
  }
  const identifier = id.toUpperCase();
  return { label: identifier, kind: null, linear: { workspace, identifier } };
}

function github(url: URL): Matched {
  if (url.host !== "github.com") {
    return null;
  }
  const [owner, repo, area, ref] = segments(url);
  if (owner === undefined || owner === "" || repo === undefined || repo === "" || owner.startsWith("-")) {
    return null;
  }
  const slug = `${owner}/${repo.replace(/\.git$/, "")}`;
  if ((area === "pull" || area === "issues" || area === "discussions") && ref !== undefined && /^\d+$/.test(ref)) {
    return { label: `${slug}#${ref}`, kind: area === "pull" ? "pull" : "issue", linear: null };
  }
  if (area === "commit" && ref !== undefined && /^[0-9a-f]{7,40}$/i.test(ref)) {
    return { label: `${slug}@${ref.slice(0, 7)}`, kind: "commit", linear: null };
  }
  return label(slug);
}

const MATCHERS: ReadonlyArray<readonly [AppLinkId, (url: URL) => Matched]> = [
  ["notion", notion],
  ["slack", slack],
  ["linear", linear],
  ["github", github],
];

export function matchAppLink(raw: string): AppLinkMatch | null {
  const text = raw.trim();
  if (text === "" || /\s/.test(text) || !/^https?:\/\//i.test(text)) {
    return null;
  }
  let url: URL;
  try {
    url = new URL(text);
  } catch {
    return null;
  }
  url.hostname = url.hostname.toLowerCase().replace(/^www\./, "");
  for (const [app, match] of MATCHERS) {
    const m = match(url);
    if (m !== null) {
      return { app, url: text, label: m.label, kind: m.kind, linear: m.linear };
    }
  }
  return null;
}

function clean(text: string | null): string {
  return (text ?? "").replace(/\s+/g, " ").trim().replace(/[[\]]/g, (c) => `\\${c}`);
}

export function formatAppLink(match: AppLinkMatch, text: string | null): string {
  const c = clean(text);
  return `[${c === "" ? match.label : c}](${match.url})`;
}

export type LinearIssueRef = { workspace: string; identifier: string; url: string };

export function parseLinearIssueUrl(raw: string): LinearIssueRef | null {
  const m = matchAppLink(raw);
  if (m === null || m.linear === null) {
    return null;
  }
  return { workspace: m.linear.workspace, identifier: m.linear.identifier, url: m.url };
}

export function formatLinearIssueLink(ref: LinearIssueRef, title: string | null): string {
  const c = clean(title);
  return `[${c === "" ? ref.identifier : `${ref.identifier}: ${c}`}](${ref.url})`;
}
