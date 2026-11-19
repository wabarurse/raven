import { expect, test } from "bun:test";
import { backToList, chord, key, typeText } from "../kit/drive";
import type { Harness } from "../kit/harness";
import { snapshotAtBothSizes } from "./snap";

const WORDS = ["river", "garden", "library", "mountain", "harbour", "meadow", "orchard", "station", "bridge", "market", "forest", "island"];

function title(n: number): string {
  const w = WORDS.length;
  return `${WORDS[n % w] ?? ""} ${WORDS[(Math.floor(n / w) + 3 * n) % w] ?? ""}${n >= w ? ` ${String(Math.floor(n / w))}` : ""}`;
}

export function sixty(): [string, string][] {
  let state = 0x9e3779b9;
  const next = (below: number): number => {
    state = (state ^ (state << 13)) >>> 0;
    state = (state ^ (state >>> 17)) >>> 0;
    state = (state ^ (state << 5)) >>> 0;
    return state % below;
  };
  return Array.from({ length: 60 }, (_, n): [string, string] => {
    let text = "";
    if (n === 58) {
      text += `[[${title(59)}]] `;
    } else if (n === 59) {
      text += `[[${title(58)}]] `;
    } else if (n !== 0) {
      const target = next(2) === 0 ? next(Math.min(5, n)) : next(n);
      text += `[[${title(target)}]] `;
      if (next(4) === 0) {
        text += `[[${title(next(n))}]] `;
      }
    }
    if (n === 30) {
      text += "[[a note not written yet]] ";
    }
    if (n % 5 === 0) {
      text += n % 10 === 0 ? "#project" : "#idea";
    }
    return [title(n), text];
  });
}

export function showGraph(h: Harness): void {
  backToList(h);
  chord(h, "M", { shift: true });
}

function snap(name: string, arrange: (h: Harness) => void): void {
  snapshotAtBothSizes(name, sixty(), (h) => {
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
