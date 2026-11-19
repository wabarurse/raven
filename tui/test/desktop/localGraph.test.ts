import { expect, test } from "bun:test";
import { DEFAULT_GRAPH_SETTINGS } from "../../../shared/graph/src/model";
import { ex, open, pages, screen } from "../kit/drive";
import { graphNodes, set } from "../kit/graph";
import { Harness } from "../kit/harness";

const NOTES: [string, string][] = [
  ["Hub", "[[North]] [[East]] [[South]] [[West]]"],
  ["North", "[[Hub]] #topic"],
  ["East", "[[Hub]] [[Far]]"],
  ["South", "[[Hub]] #topic"],
  ["West", "[[Hub]]"],
  ["Far", "[[East]]"],
  ["Alone", "nothing here"],
];
const sorted = (xs: string[]): string[] => [...xs].sort();

test(":graph in a note is desktop's local graph: notes only, around the note, depth from settings, orphans shown", () => {
  const h = Harness.withNotes(120, 40, NOTES);
  open(h, "East");
  const east = h.app.note?.id ?? "";
  ex(h, "graph");
  expect(pages(h)).toEqual(["list", "East", "graph"]);
  expect(h.app.graph.settings).toEqual({ ...DEFAULT_GRAPH_SETTINGS, groups: [], scope: "notes", focus: `note:${east}`, orphans: true, query: "" });
  expect(sorted(graphNodes(h))).toEqual(["East", "Far", "Hub"]);
  expect(screen(h).split("\n")[0]).toContain("graph · East");
  set(h, "graph.depth", "2");
  ex(h, "settings");
  expect(sorted(graphNodes(h))).toEqual(["East", "Far", "Hub", "North", "South", "West"]);
  ex(h, "q");
  expect(pages(h)).toEqual(["list", "East"]);
  ex(h, "q");
  ex(h, "graph");
  expect(h.app.graph.settings.focus).toBe("");
  expect(sorted(graphNodes(h))).toEqual(["East", "Far", "Hub", "North", "South", "West"]);
});

test("scope = notes in settings.toml is desktop's 'notes only' (tags stay, as in shared/graph buildGraph)", () => {
  const h = Harness.withNotes(120, 40, NOTES);
  set(h, "graph.tags", "true");
  set(h, "graph.scope", "notes");
  ex(h, "settings");
  ex(h, "graph");
  expect(h.app.graph.settings.scope).toBe("notes");
  expect(graphNodes(h)).toContain("#topic");
  expect(h.graphSent.length).toBeGreaterThan(0);
});
