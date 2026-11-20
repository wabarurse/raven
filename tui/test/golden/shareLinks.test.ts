import { expect, test } from "bun:test";
import { z } from "zod";
import * as s from "../../src/core/shareLinks";
import { expected } from "./load";

const Golden = z.object({
  messages: z.record(z.string(), z.string()),
  graphPath: z.string(),
  paths: z.array(z.object({ id: z.string(), note: z.string(), subgraph: z.string() })),
  urls: z.array(z.object({ base: z.string(), graph: z.string(), ids: z.array(z.object({ id: z.string(), note: z.string(), subgraph: z.string() })) })),
  actions: z.array(
    z.object({
      base: z.string(),
      bridgeFails: z.boolean(),
      note: z.object({ id: z.string().optional(), isPublic: z.boolean().optional() }).nullable().optional(),
      action: z.string(),
      opened: z.array(z.string()),
      copied: z.array(z.string()),
      toasts: z.array(z.object({ kind: z.enum(["success", "error"]), message: z.string() })),
    }),
  ),
});

const golden = expected("shareLinks", Golden);

test("paths urls and wording match the typescript", () => {
  expect(golden.messages).toEqual({
    LINK_OPEN_FAILED: s.LINK_OPEN_FAILED,
    NOTE_NOT_PUBLIC: s.NOTE_NOT_PUBLIC,
    SUBGRAPH_NOT_PUBLIC: s.SUBGRAPH_NOT_PUBLIC,
    LINK_COPIED: s.LINK_COPIED,
    LINK_COPY_FAILED: s.LINK_COPY_FAILED,
  });
  expect(s.SHARE_GRAPH_PATH).toBe(golden.graphPath);
  for (const c of golden.paths) {
    expect([s.shareNotePath(c.id), s.shareSubgraphPath(c.id)]).toEqual([c.note, c.subgraph]);
  }
  for (const c of golden.urls) {
    expect(s.shareGraphUrl(c.base)).toBe(c.graph);
    for (const each of c.ids) {
      expect([s.shareNoteUrl(each.id, c.base), s.shareSubgraphUrl(each.id, c.base)]).toEqual([each.note, each.subgraph]);
    }
  }
});

test("actions match the typescript", () => {
  expect(golden.actions.length).toBeGreaterThanOrEqual(18);
  for (const c of golden.actions) {
    const id = c.note?.id ?? "";
    const isPublic = c.note?.isPublic ?? false;
    const seen: string[] = [];
    const door = (url: string): boolean => {
      if (c.bridgeFails) {
        return false;
      }
      seen.push(url);
      return true;
    };
    const toast = c.action === "openNote" ? s.openNoteLink(id, isPublic, c.base, door) : c.action === "copySubgraph" ? s.copySubgraphLink(id, isPublic, c.base, door) : s.openGraphLink(c.base, door);
    const copy = c.action === "copySubgraph";
    expect(copy ? [] : seen).toEqual(c.opened);
    expect(copy ? seen : []).toEqual(c.copied);
    expect(toast === null ? [] : [toast]).toEqual(c.toasts);
  }
});
