import { Editor } from "../../core/editor/editor";
import type { Mode } from "../../core/editor/core";
import type { TableMenu } from "../../core/editor/table";
import type { Note } from "../../core/knowledge";
import type { CompletionPopup } from "./complete";

export const MULTI_CLICK_MS = 400;

export class Open {
  id: string;
  title: string;
  editor: Editor;
  savedRevision = 0;
  dirtyAt: number | null = null;
  inFlight: [number, number] | null = null;
  completion: CompletionPopup | null = null;
  embeds = false;
  tableMenu: TableMenu | null = null;
  openedDepth = 0;
  lastClick: [number, number, number, number] | null = null;

  constructor(note: Note) {
    this.id = note.id;
    this.title = note.title;
    this.editor = new Editor(note.content);
  }

  isUnsaved(): boolean {
    const revision = this.editor.revision();
    const sent = this.inFlight === null ? null : this.inFlight[1];
    return revision !== this.savedRevision && sent !== revision;
  }

  clickCount(now: number, x: number, y: number): number {
    const last = this.lastClick;
    let count = 1;
    if (last !== null && Math.max(0, now - last[0]) <= MULTI_CLICK_MS && last[1] === x && last[2] === y) {
      count = (last[3] % 3) + 1;
    }
    this.lastClick = [now, x, y, count];
    return count;
  }
}

export function modeName(mode: Mode): string {
  if (mode === "live") {
    return "live";
  }
  return mode === "source" ? "source" : "read";
}

function modeNamed(name: string): Mode | null {
  const all: Mode[] = ["live", "source", "reading"];
  return all.find((m) => modeName(m) === name) ?? null;
}

export function modesFromSetting(value: unknown): Map<string, Mode> {
  const out = new Map<string, Mode>();
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    return out;
  }
  for (const [id, name] of Object.entries(value)) {
    if (typeof name === "string") {
      const mode = modeNamed(name);
      if (mode !== null) {
        out.set(id, mode);
      }
    }
  }
  return out;
}

export function modesToSetting(modes: ReadonlyMap<string, Mode>): Record<string, string> {
  const out: Record<string, string> = {};
  for (const id of [...modes.keys()].sort()) {
    const mode = modes.get(id);
    if (mode !== undefined) {
      out[id] = modeName(mode);
    }
  }
  return out;
}
