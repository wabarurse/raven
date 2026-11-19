import { normalizeNewlines, type Selection } from "../../core/editor/history";
import { Vim, type NoteState } from "../../core/vim/engine";
import type { Clipboard } from "../../core/vim/registers";

export const WHEEL_LINES = 3;
export const SCROLLOFF = 5;

class SharedClip implements Clipboard {
  text: string | null = null;
  outgoing: string[] = [];

  get(): string | null {
    return this.text;
  }

  set(text: string): void {
    this.text = text;
    this.outgoing.push(text);
  }
}

export class VimState {
  clip = new SharedClip();
  engine: Vim;
  notes = new Map<string, NoteState>();
  jumps: [string, number][] = [];
  jumpAt = 0;
  alternate: string | null = null;
  walking = false;
  last: [string, number, Selection] | null = null;
  press: number | null = null;
  pasteWanted = false;
  registerNext = false;
  insertNew = false;
  numbers = false;
  relative = false;
  scrolloff = SCROLLOFF;
  scrolled: [number, number] | null = null;
  yanked = false;
  displayGoal: [number, number] | null = null;

  constructor() {
    this.engine = new Vim(this.clip);
    this.engine.options.scrolloff = SCROLLOFF;
  }

  clipboardRead(text: string | null): void {
    if (text !== null) {
      this.clip.text = normalizeNewlines(text);
    }
  }

  hasCopies(): boolean {
    return this.clip.outgoing.length > 0;
  }

  takeCopies(): string[] {
    const out = this.clip.outgoing;
    this.clip.outgoing = [];
    return out;
  }
}
