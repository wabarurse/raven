import type { App } from "../app/app";
import type { Command, Event } from "../app/event";
import { Frame } from "../view/frame";

export type Carry = (command: Command) => boolean;

export type Screen = {
  size(): [number, number];
  show(frame: Frame, app: App): void;
};

export class Loop {
  private queue: Event[] = [];
  private scheduled = false;
  private timer: ReturnType<typeof setTimeout> | null = null;
  private stopped = false;
  private started = performance.now();
  pendingAfter: Command[] = [];
  frames = 0;
  drawTotalMs = 0;
  drawMaxMs = 0;
  firstFrameMs: number | null = null;
  firstListedFrameMs: number | null = null;
  reloadMs: number | null = null;

  constructor(
    private app: App,
    private screen: Screen,
    private carry: Carry,
    private onStop: () => void,
    launched: number,
  ) {
    this.started = launched;
  }

  now(): number {
    return Math.max(0, Math.floor(performance.now() - this.started));
  }

  send(event: Event): void {
    if (this.stopped) {
      return;
    }
    this.queue.push(event);
    this.schedule();
  }

  run(commands: Command[]): void {
    this.carryAll(commands);
    this.schedule();
  }

  private schedule(): void {
    if (this.scheduled || this.stopped) {
      return;
    }
    this.scheduled = true;
    setImmediate(() => {
      this.scheduled = false;
      this.pump();
    });
  }

  private carryAll(commands: Command[]): void {
    for (const command of commands) {
      if (!this.carry(command)) {
        this.stop();
        return;
      }
    }
  }

  private pump(): void {
    if (this.stopped) {
      return;
    }
    for (let event = this.queue.shift(); event !== undefined; event = this.queue.shift()) {
      this.carryAll(this.app.update(event, this.now()));
      if (this.stopped) {
        return;
      }
    }
    while (this.pendingAfter.length > 0) {
      const after = this.pendingAfter;
      this.pendingAfter = [];
      this.carryAll(after);
    }
    if (this.app.needsDraw()) {
      this.draw();
    }
    this.arm();
  }

  draw(): void {
    const began = performance.now();
    const [width, height] = this.screen.size();
    const frame = new Frame({ x: 0, y: 0, width, height });
    this.app.view(frame);
    this.screen.show(frame, this.app);
    for (const request of this.app.attach.takeWanted()) {
      this.carry({ t: "files", request });
    }
    const took = performance.now() - began;
    this.frames += 1;
    this.drawTotalMs += took;
    this.drawMaxMs = Math.max(this.drawMaxMs, took);
    const since = performance.now() - this.started;
    this.firstFrameMs = this.firstFrameMs ?? since;
    if (this.app.loaded) {
      this.firstListedFrameMs = this.firstListedFrameMs ?? since;
    }
  }

  private arm(): void {
    if (this.timer !== null) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    const deadline = this.app.nextDeadline();
    if (deadline === null || this.stopped) {
      return;
    }
    this.timer = setTimeout(() => {
      this.timer = null;
      this.send({ t: "tick" });
    }, Math.max(0, deadline - this.now()));
  }

  stop(): void {
    if (this.stopped) {
      return;
    }
    this.stopped = true;
    if (this.timer !== null) {
      clearTimeout(this.timer);
    }
    this.onStop();
  }
}
