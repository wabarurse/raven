import { setSetting } from "../../src/store/settings";
import { join } from "node:path";
import { dot } from "../../src/app/graph/canvas";
import { backToList, chord, draw, screen } from "./drive";
import type { Harness } from "./harness";

export function graphNodes(h: Harness): string[] {
  return h.app.graph.model.graph.nodes.map((n) => n.label);
}

export function graphNode(h: Harness, label: string): number {
  const at = h.app.graph.model.graph.nodes.findIndex((n) => n.label === label);
  if (at < 0) {
    throw new Error(`no node ${label} in ${JSON.stringify(graphNodes(h))}`);
  }
  return at;
}

export function graphLabels(h: Harness): string[] {
  draw(h);
  return h.app.graph.canvas.labels.map((l) => h.app.graph.model.graph.nodes[l.node]?.label ?? "");
}

export function graphCell(h: Harness, label: string): [number, number] {
  draw(h);
  const cell = h.app.graph.canvas.cellOfNode(graphNode(h, label));
  if (cell === null) {
    throw new Error(`${label} is not on the canvas:\n${screen(h)}`);
  }
  return cell;
}

export function graphPosition(h: Harness, label: string): [number, number] {
  const node = graphNode(h, label);
  return [h.app.graph.xs[node] ?? 0, h.app.graph.ys[node] ?? 0];
}

export function graphDot(h: Harness, label: string): [number, number] {
  draw(h);
  const [x, y] = graphPosition(h, label);
  const a = h.app.graph.canvas.area;
  return dot(h.app.graph.view, [a.width, a.height], x, y);
}

export function lastToast(h: Harness): string | null {
  const t = h.app.shell.toasts[h.app.shell.toasts.length - 1];
  return t === undefined ? null : t.text;
}

export function cellText(h: Harness, column: number, row: number): string {
  const line = screen(h).split("\n")[row] ?? "";
  return [...line][column] ?? "";
}

export function set(h: Harness, key: string, value: string): void {
  const r = setSetting(join(h.dir, "settings.toml"), key, value);
  if (!r.ok) {
    throw new Error(r.error);
  }
}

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

