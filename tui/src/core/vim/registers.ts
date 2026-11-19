export type RegKind = { t: "char" } | { t: "line" } | { t: "block"; width: number };

export const CHARWISE: RegKind = { t: "char" };
export const LINEWISE: RegKind = { t: "line" };

export function block(width: number): RegKind {
  return { t: "block", width };
}

export function vimType(kind: RegKind): string {
  if (kind.t === "char") {
    return "v";
  }
  if (kind.t === "line") {
    return "V";
  }
  return `b${String(kind.width)}`;
}

export function kindEq(a: RegKind, b: RegKind): boolean {
  if (a.t === "block" && b.t === "block") {
    return a.width === b.width;
  }
  return a.t === b.t;
}

export type Register = { text: string; kind: RegKind };

export function register(text: string, kind: RegKind): Register {
  return { text, kind };
}

export type Clipboard = {
  get(): string | null;
  set(text: string): void;
};

export class MemoryClipboard implements Clipboard {
  value: string | null;

  constructor(value: string | null = null) {
    this.value = value;
  }

  get(): string | null {
    return this.value;
  }

  set(text: string): void {
    this.value = text;
  }
}

function isUpper(c: string): boolean {
  return /^[A-Z]$/.test(c);
}

function slot(name: string): number | null {
  if (/^[0-9]$/.test(name)) {
    return name.charCodeAt(0) - 48;
  }
  if (/^[a-z]$/.test(name)) {
    return 10 + name.charCodeAt(0) - 97;
  }
  if (isUpper(name)) {
    return 10 + name.charCodeAt(0) - 65;
  }
  if (name === "-") {
    return 36;
  }
  return null;
}

const SLOTS = 37;

export class Registers {
  private slots: Array<Register | null> = new Array<Register | null>(SLOTS).fill(null);
  private previous: number | null = null;
  search: string | null = null;
  inserted: string | null = null;
  command: string | null = null;
  readonly clipboard: Clipboard;
  private clipWritten: Register | null = null;

  constructor(clipboard: Clipboard) {
    this.clipboard = clipboard;
  }

  private writeClipboard(reg: Register): void {
    this.clipboard.set(reg.text);
    this.clipWritten = { text: reg.text, kind: reg.kind };
  }

  private readClipboard(): Register | null {
    const text = this.clipboard.get();
    if (text === null) {
      return null;
    }
    if (this.clipWritten !== null && this.clipWritten.text === text) {
      return { text: this.clipWritten.text, kind: this.clipWritten.kind };
    }
    return { text, kind: text.endsWith("\n") ? LINEWISE : CHARWISE };
  }

  private store(at: number, reg: Register, append: boolean, previous: boolean): void {
    const old = this.slots[at] ?? null;
    const value = old !== null && append ? appendRegister(old, reg) : reg;
    this.slots[at] = value;
    if (previous) {
      this.previous = at;
      this.writeClipboard(value);
    }
  }

  yank(name: string | null, reg: Register): void {
    if (name === "_") {
      return;
    }
    if (name === "+" || name === "*") {
      this.writeClipboard(reg);
      return;
    }
    if (name !== null) {
      const s = slot(name);
      if (s !== null) {
        this.store(s, reg, isUpper(name), true);
      } else {
        this.store(0, reg, false, true);
      }
      return;
    }
    this.store(0, reg, false, true);
  }

  delete(name: string | null, reg: Register, multiline: boolean, regOne: boolean): void {
    if (name === "_") {
      return;
    }
    const isNamed = name !== null && name !== "+" && name !== "*";
    if (name !== null) {
      if (name === "+" || name === "*") {
        this.writeClipboard(reg);
      } else {
        const s = slot(name);
        if (s !== null) {
          this.store(s, reg, isUpper(name), false);
        } else {
          this.store(0, reg, false, false);
        }
      }
    }
    if (multiline || regOne || isNamed) {
      for (let n = 9; n >= 2; n--) {
        this.slots[n] = this.slots[n - 1] ?? null;
        this.slots[n - 1] = null;
      }
      this.store(1, reg, false, true);
    }
    if ((name === null || name === "+" || name === "*") && !multiline) {
      this.store(36, reg, false, true);
    }
  }

  get(name: string | null): Register | null {
    if (name === null || name === '"' || name === "+" || name === "*") {
      const clip = this.readClipboard();
      if (clip !== null) {
        return clip;
      }
      return this.previous === null ? null : (this.slots[this.previous] ?? null);
    }
    if (name === "/") {
      return this.search === null ? null : register(this.search, CHARWISE);
    }
    if (name === ".") {
      return this.inserted === null ? null : register(this.inserted, CHARWISE);
    }
    if (name === ":") {
      return this.command === null ? null : register(this.command, CHARWISE);
    }
    if (name === "_") {
      return null;
    }
    const s = slot(name);
    return s === null ? null : (this.slots[s] ?? null);
  }

  peek(name: string): Register | null {
    if (name === '"') {
      return this.previous === null ? null : (this.slots[this.previous] ?? null);
    }
    if (name === "/") {
      return this.search === null ? null : register(this.search, CHARWISE);
    }
    const s = slot(name);
    return s === null ? null : (this.slots[s] ?? null);
  }

  set(name: string, reg: Register): void {
    const s = slot(name);
    if (s === null) {
      return;
    }
    const old = this.slots[s] ?? null;
    this.slots[s] = old !== null && isUpper(name) ? appendRegister(old, reg) : reg;
  }

  static nextNumbered(name: string): string {
    if (/^[1-8]$/.test(name)) {
      return String.fromCharCode(name.charCodeAt(0) + 1);
    }
    return name;
  }
}

function appendRegister(old: Register, next: Register): Register {
  if (old.kind.t === "line") {
    let text = old.text + next.text;
    if (!text.endsWith("\n")) {
      text += "\n";
    }
    return register(text, LINEWISE);
  }
  if (next.kind.t === "line") {
    return register(`${old.text}\n${next.text}`, LINEWISE);
  }
  return register(old.text + next.text, old.kind);
}
