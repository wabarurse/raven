import { expect, test } from "bun:test";
import { ex, key, typeText } from "../kit/drive";
import { set, showGraph, sixty } from "../kit/graph";
import type { Harness } from "../kit/harness";
import { snapshotAtBothSizes } from "./snap";

function snap(name: string, arrange: (h: Harness) => void): void {
  snapshotAtBothSizes(name, sixty(), (h) => {
    set(h, "graph.tags", "true");
    set(h, "graph.orphans", "true");
    ex(h, "settings");
    showGraph(h);
    arrange(h);
  });
}

test("sixty notes", () =>
  snap("graph_sixty", (h) => {
    expect(h.app.graph.model.graph.nodes.length).toBe(63);
    expect(h.app.graph.settling).toBe(false);
  }));

test("a focused node lights its neighbours and dims the rest", () =>
  snap("graph_focus", (h) => {
    key(h, "tab");
    key(h, "tab");
  }));

test("the filter dims what does not match", () =>
  snap("graph_filter", (h) => {
    key(h, "/");
    typeText(h, "tag:project");
    key(h, "enter");
  }));
