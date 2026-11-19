import type { Event } from "../../app/event";
import type { FilesEvent, FilesRequest } from "../../app/attach/files";
import type { FilesService } from "./service";

export class FilesRunner {
  private queue: FilesRequest[] = [];
  private busy = false;

  constructor(private service: FilesService, private send: (e: Event) => void) {}

  request(request: FilesRequest): void {
    this.queue.push(request);
    if (!this.busy) {
      this.busy = true;
      this.drain().then(
        () => {
          this.busy = false;
        },
        () => {
          this.busy = false;
        },
      );
    }
  }

  private async drain(): Promise<void> {
    for (let request = this.queue.shift(); request !== undefined; request = this.queue.shift()) {
      let events: FilesEvent[];
      try {
        events = await this.service.answer(request);
      } catch {
        this.service.pictures.decoded = null;
        this.service.pictures.pdf = null;
        this.service.pictures.dropDocument();
        events = [{ t: "failed", why: "an attachment could not be read" }];
      }
      for (const event of events) {
        this.send({ t: "files", event });
      }
      await new Promise<void>((resolve) => setImmediate(resolve));
      if (this.queue.length === 0) {
        for (const event of await this.service.idle()) {
          this.send({ t: "files", event });
        }
      }
    }
  }
}
