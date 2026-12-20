import { expect, test } from "bun:test";
import { z } from "zod";
import { APP_LINK_IDS, appLinkName, formatAppLink, matchAppLink } from "../../src/core/app-links";
import { expected } from "./load";

const Golden = z.object({
  registry: z.array(z.object({ id: z.enum(["notion", "slack", "linear", "github"]), name: z.string() })),
  match: z.array(z.object({ raw: z.string(), match: z.unknown(), link: z.string().nullable() })),
  format: z.array(z.object({ url: z.string(), text: z.string().nullable(), link: z.string() })),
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
  }
});
