import type { Event } from "../app/event";
import { FRAME_MS, GraphWorker, newest, type GraphRequest } from "../app/graph/model";

export const FAILED = "the graph could not be drawn: its layout failed";

export class GraphRunner {
  private worker = new GraphWorker();
  private waiting: GraphRequest[] = [];
  private timer: ReturnType<typeof setTimeout> | null = null;
  private stopped = false;

  constructor(private send: (e: Event) => void) {}

  request(request: GraphRequest): void {
    this.waiting.push(request);
    this.schedule(0);
  }

  stop(): void {
    this.stopped = true;
    if (this.timer !== null) {
      clearTimeout(this.timer);
    }
  }

  private schedule(ms: number): void {
    if (this.timer !== null || this.stopped) {
      return;
    }
    this.timer = setTimeout(() => {
      this.timer = null;
      this.tick();
    }, ms);
  }

  private guarded(work: () => void): void {
    try {
      work();
    } catch {
      this.worker = new GraphWorker();
      this.send({ t: "notice", text: FAILED });
    }
  }

  private tick(): void {
    const began = performance.now();
    if (this.waiting.length > 0) {
      const batch = newest(this.waiting);
      this.waiting = [];
      for (const request of batch) {
        this.guarded(() => {
          for (const event of this.worker.handle(request)) {
            this.send({ t: "graph", event });
          }
        });
      }
    } else {
      this.guarded(() => {
        const frame = this.worker.advance(true);
        if (frame !== null) {
          this.send({ t: "graph", event: frame });
        }
      });
    }
    if (this.waiting.length > 0 || this.worker.running()) {
      this.schedule(Math.max(0, FRAME_MS - (performance.now() - began)));
    }
  }
}
