import { Terminal as Xterm } from "@xterm/headless";
import { binary } from "./bin";

export const TIMEOUT_MS = 10_000;

export type Modes = { alternateScreen: boolean; mouseCapture: boolean; bracketedPaste: boolean; cursorHidden: boolean };

export const RESTORED: Modes = { alternateScreen: false, mouseCapture: false, bracketedPaste: false, cursorHidden: false };

const live: Session[] = [];

export function closeAll(): void {
  for (const s of live.splice(0)) {
    s.kill();
  }
}

export class Session {
  private readonly vt: Xterm;
  private readonly bytes: number[] = [];
  private hidden = false;
  private closed = false;
  private pending = 0;
  private exitCode: number | null = null;
  private responder: ((chunk: string) => string) | null = null;

  private constructor(
    private readonly proc: Bun.Subprocess,
    private readonly term: Bun.Terminal,
    vt: Xterm,
  ) {
    this.vt = vt;
  }

  static spawn(dir: string, cols: number, rows: number, env: Record<string, string> = {}, args: string[] = []): Session {
    const vt = new Xterm({ cols, rows, allowProposedApi: true, scrollback: 0 });
    let session: Session | null = null;
    const term = new Bun.Terminal({
      cols,
      rows,
      data: (_t, data) => {
        if (session !== null) {
          session.take(data);
        }
      },
    });
    const proc = Bun.spawn([...binary(), ...args], {
      terminal: term,
      cwd: dir,
      env: {
        PATH: process.env.PATH ?? "/usr/bin:/bin",
        TERM: "xterm-256color",
        COLORTERM: "truecolor",
        HOME: dir,
        RAVEN_USER_DATA_DIR: dir,
        RAVEN_TUI_LOOPBACK_ONLY: "1",
        RAVEN_TUI_CLIPBOARD: "osc52",
        RAVEN_DESKTOP_BIN: "none",
        RAVEN_TUI_OPENER: "none",
        RAVEN_TUI_IMAGES: "halfblocks",
        BUN_RUNTIME_TRANSPILER_CACHE_PATH: "0",
        ...env,
      },
    });
    session = new Session(proc, term, vt);
    const s = session;
    vt.parser.registerCsiHandler({ prefix: "?", final: "h" }, (params) => s.dectcem(params, false));
    vt.parser.registerCsiHandler({ prefix: "?", final: "l" }, (params) => s.dectcem(params, true));
    void proc.exited.then((code) => {
      s.exitCode = code;
    });
    live.push(session);
    return session;
  }

  private dectcem(params: (number | number[])[], hide: boolean): boolean {
    if (params.includes(25)) {
      this.hidden = hide;
    }
    return false;
  }

  respond(handler: (chunk: string) => string): void {
    this.responder = handler;
  }

  private take(data: Uint8Array): void {
    for (const b of data) {
      this.bytes.push(b);
    }
    if (this.responder !== null) {
      const reply = this.responder(new TextDecoder().decode(data));
      if (reply !== "") {
        this.term.write(reply);
      }
    }
    this.pending += 1;
    this.vt.write(data, () => {
      this.pending -= 1;
    });
  }

  send(text: string): void {
    this.term.write(text);
  }

  screen(): string {
    const buffer = this.vt.buffer.active;
    const rows: string[] = [];
    for (let y = 0; y < this.vt.rows; y++) {
      rows.push((buffer.getLine(buffer.viewportY + y)?.translateToString(true, 0, this.vt.cols) ?? "").trimEnd());
    }
    return rows.join("\n").trimEnd();
  }

  colouredRows(c: [number, number, number]): number {
    const want = (c[0] << 16) | (c[1] << 8) | c[2];
    const buffer = this.vt.buffer.active;
    let rows = 0;
    for (let y = 0; y < this.vt.rows; y++) {
      const line = buffer.getLine(buffer.viewportY + y);
      let hit = false;
      for (let x = 0; line !== undefined && x < this.vt.cols && !hit; x++) {
        const cell = line.getCell(x);
        hit = cell !== undefined && ((cell.isFgRGB() && cell.getFgColor() === want) || (cell.isBgRGB() && cell.getBgColor() === want));
      }
      rows += hit ? 1 : 0;
    }
    return rows;
  }

  modes(): Modes {
    const m = this.vt.modes;
    return { alternateScreen: this.vt.buffer.active.type === "alternate", mouseCapture: m.mouseTrackingMode !== "none", bracketedPaste: m.bracketedPasteMode, cursorHidden: this.hidden };
  }

  cursor(): [number, number] {
    const b = this.vt.buffer.active;
    return [b.cursorY, b.cursorX];
  }

  raw(): Uint8Array {
    return Uint8Array.from(this.bytes);
  }

  rawText(): string {
    return new TextDecoder().decode(this.raw());
  }

  async waitFor(what: string, ready: (screen: string) => boolean, timeoutMs = TIMEOUT_MS): Promise<string> {
    const deadline = Date.now() + timeoutMs;
    for (;;) {
      const screen = this.screen();
      if (this.pending === 0 && ready(screen)) {
        return screen;
      }
      if (Date.now() > deadline) {
        throw new Error(`timed out waiting for ${what}; the screen was:\n${screen}\n(modes: ${JSON.stringify(this.modes())})`);
      }
      await Bun.sleep(10);
    }
  }

  waitForText(needle: string, timeoutMs = TIMEOUT_MS): Promise<string> {
    return this.waitFor(JSON.stringify(needle) + " on screen", (s) => s.includes(needle), timeoutMs);
  }

  resize(cols: number, rows: number): void {
    this.term.resize(cols, rows);
    this.vt.resize(cols, rows);
    if (this.exitCode === null) {
      process.kill(this.proc.pid, "SIGWINCH");
    }
  }

  pid(): number {
    return this.proc.pid;
  }

  signal(name: NodeJS.Signals): void {
    process.kill(this.proc.pid, name);
  }

  async waitExit(timeoutMs = TIMEOUT_MS): Promise<number> {
    const deadline = Date.now() + timeoutMs;
    while (this.exitCode === null) {
      if (Date.now() > deadline) {
        throw new Error(`the program did not exit; the screen was:\n${this.screen()}`);
      }
      await Bun.sleep(10);
    }
    let seen = this.bytes.length;
    let quiet = Date.now();
    while (Date.now() < deadline && !this.closed) {
      if (this.bytes.length !== seen) {
        seen = this.bytes.length;
        quiet = Date.now();
      } else if (Date.now() - quiet > 150 && this.pending === 0) {
        break;
      }
      await Bun.sleep(10);
    }
    return this.exitCode;
  }

  exited(): number | null {
    return this.exitCode;
  }

  kill(): void {
    if (this.exitCode === null) {
      this.proc.kill("SIGKILL");
    }
    this.closed = true;
    this.term.close();
    this.vt.dispose();
  }
}
