import { BoxRenderable, type CliRenderer, type OptimizedBuffer } from "@opentui/core";
import type { App } from "../app/app";
import type { Event } from "../app/event";
import { cursorShape, type CursorShape } from "../app/vim/session";
import type { Frame } from "../view/frame";
import { toKeyEvent } from "./keys";
import type { Screen } from "./loop";
import { toMouseEvent } from "./mouse";
import { blit } from "./screen";
import { PictureCache } from "./pictures";
import { SizedOverlay } from "./sized";

const SHAPES: Record<CursorShape, "block" | "line" | "underline"> = { block: "block", bar: "line", underline: "underline" };

export const PUSH_TITLE = "\x1b[22;0t";
export const POP_TITLE = "\x1b[23;0t";

export function titleSequence(title: string): string {
  const clean = [...title].filter((c) => (c.codePointAt(0) ?? 0) >= 0x20 && c !== "\x7f").join("");
  return `\x1b]2;${clean}\x07`;
}

export class OpenTuiScreen implements Screen {
  private last: Frame | null = null;
  private shownTitle: string | null = null;
  private shownShape: CursorShape | null = null;
  private pictures = new PictureCache();
  private sized = new SizedOverlay();
  private forcePictures = false;

  constructor(private renderer: CliRenderer) {
    renderer.addPostProcessFn((buffer: OptimizedBuffer) => {
      if (this.last !== null) {
        blit(this.last.buffer, buffer);
        this.pictures.draw(buffer, this.last.buffer.pictures);
      }
    });
    renderer.on("frame", () => {
      if (this.last !== null) {
        const out = this.pictures.iterm2(this.last.buffer.pictures, this.forcePictures, this.last.buffer) + this.sized.frame(this.last.buffer);
        this.forcePictures = false;
        if (out !== "") {
          renderer.idle().then(
            () => process.stdout.write(out),
            () => undefined,
          );
        }
      }
    });
    renderer.on("resize", () => {
      this.forcePictures = true;
    });
  }

  redrawPictures(): void {
    this.forcePictures = true;
  }

  size(): [number, number] {
    return [this.renderer.width, this.renderer.height];
  }

  show(frame: Frame, app: App): void {
    this.last = frame;
    if (app.clearScreen) {
      app.clearScreen = false;
      this.forcePictures = true;
      this.renderer.resize(this.renderer.width, this.renderer.height);
    }
    const cursor = frame.cursor;
    if (cursor === null) {
      this.renderer.setCursorPosition(0, 0, false);
    } else {
      this.renderer.setCursorPosition(cursor[0] + 1, cursor[1] + 1, true);
    }
    const shape = cursorShape(app);
    if (shape !== this.shownShape) {
      this.renderer.setCursorStyle({ style: SHAPES[shape], blinking: false });
      this.shownShape = shape;
    }
    const title = app.windowTitle();
    if (title !== this.shownTitle) {
      process.stdout.write(titleSequence(title));
      this.shownTitle = title;
    }
    this.renderer.requestRender();
  }
}

export function attachInput(renderer: CliRenderer, send: (e: Event) => void, crash: (e: unknown) => void): void {
  const guarded = (e: Event): void => {
    try {
      send(e);
    } catch (error) {
      crash(error);
    }
  };
  renderer.keyInput.on("keypress", (k) => {
    const key = toKeyEvent(k);
    if (key !== null) {
      guarded({ t: "key", key });
    }
  });
  renderer.keyInput.on("paste", (p) => {
    guarded({ t: "paste", text: new TextDecoder().decode(p.bytes) });
  });
  const surface = new BoxRenderable(renderer, { id: "raven-input", position: "absolute", left: 0, top: 0, width: "100%", height: "100%", shouldFill: false });
  surface.onMouse = (e): void => {
    const mouse = toMouseEvent(e);
    if (mouse !== null) {
      guarded({ t: "mouse", mouse });
    }
  };
  renderer.root.add(surface);
  renderer.on("resize", (width: number, height: number) => {
    guarded({ t: "resize", width, height });
  });
  renderer.on("focus", () => guarded({ t: "focusGained" }));
  process.on("SIGTERM", () => guarded({ t: "terminate" }));
  process.on("SIGHUP", () => guarded({ t: "terminate" }));
  process.on("SIGINT", () => guarded({ t: "terminate" }));
}
