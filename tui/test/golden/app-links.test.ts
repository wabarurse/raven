import { expect, test } from "bun:test";
import { z } from "zod";
import { APP_LINK_IDS, appLinkName, formatAppLink, formatLinearIssueLink, matchAppLink, parseLinearIssueUrl } from "../../src/core/app-links";
import { expected } from "./load";

const Ref = z.object({ workspace: z.string(), identifier: z.string(), url: z.string() }).nullable();
const Golden = z.object({
  registry: z.array(z.object({ id: z.enum(["notion", "slack", "linear", "github"]), name: z.string() })),
  match: z.array(z.object({ raw: z.string(), match: z.unknown(), link: z.string().nullable(), linear: Ref })),
  format: z.array(z.object({ url: z.string(), text: z.string().nullable(), link: z.string(), linear: z.string().nullable() })),
});
const golden = expected("appLinks", Golden);

test("the app link registry and matches are the TypeScript's", () => {
  expect(APP_LINK_IDS.map((id) => ({ id, name: appLinkName(id) }))).toEqual(golden.registry);
  expect(golden.match.length).toBeGreaterThan(20);
  for (const c of golden.match) {
    const m = matchAppLink(c.raw);
    expect(m).toEqual(c.match === null ? null : m);
    expect(JSON.parse(JSON.stringify(m))).toEqual(c.match);
    expect(m === null ? null : formatAppLink(m, null)).toBe(c.link);
    expect(parseLinearIssueUrl(c.raw)).toEqual(c.linear);
  }
});

test("links are written as the TypeScript writes them", () => {
  for (const c of golden.format) {
    const m = matchAppLink(c.url);
    expect(m).not.toBeNull();
    if (m === null) {
      continue;
    }
    expect(formatAppLink(m, c.text)).toBe(c.link);
    const ref = parseLinearIssueUrl(c.url);
    expect(ref === null ? null : formatLinearIssueLink(ref, c.text)).toBe(c.linear);
  }
});
