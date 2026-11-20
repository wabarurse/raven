import { expect, test } from "bun:test";
import { DEFAULT_GRAPH_SETTINGS } from "../../../shared/graph/src/model";
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { createIfMissing, defaultSettings, parseSettings, TEMPLATE } from "../../src/store/settings";

test("the graph's defaults are desktop's DEFAULT_GRAPH_SETTINGS, in code and in the template", () => {
  const want = { tags: DEFAULT_GRAPH_SETTINGS.tags, attachments: DEFAULT_GRAPH_SETTINGS.attachments, orphans: DEFAULT_GRAPH_SETTINGS.orphans, labels: DEFAULT_GRAPH_SETTINGS.labels, scope: DEFAULT_GRAPH_SETTINGS.scope, depth: DEFAULT_GRAPH_SETTINGS.depth };
  expect(defaultSettings().graph).toEqual(want);
  const parsed = parseSettings(TEMPLATE);
  expect(parsed.ok && parsed.data.settings.graph).toEqual(want);
});

test("a settings.toml whose [graph] the Rust app wrote and nobody edited takes desktop's defaults", () => {
  const dir = mkdtempSync(join(tmpdir(), "raven-graph-"));
  const path = join(dir, "settings.toml");
  const old = `${TEMPLATE.slice(0, TEMPLATE.indexOf("[graph]"))}[graph]                    # what the view-only graph shows (v1 G10–G13 defaults)\ntags = true\nattachments = false\norphans = true\nlabels = 1                 # 0 none, 1 hubs, 2 all\n`;
  writeFileSync(path, old);
  createIfMissing(path);
  expect(readFileSync(path, "utf8")).toBe(TEMPLATE);
  const edited = old.replace("labels = 1", "labels = 2");
  writeFileSync(path, edited);
  createIfMissing(path);
  expect(readFileSync(path, "utf8")).toBe(edited);
  rmSync(dir, { recursive: true, force: true });
});
