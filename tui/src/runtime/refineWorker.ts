import { refineMarkdown, type ChatMessage, type RefineModel } from "../../../shared/notesEngine/src/refine";
import type { RefineConfig, RefineEvent, RefineRequest } from "../app/refine/state";
import type { RefineWork } from "../core/refineManager";
import type { HttpClient } from "../net/guard";
import { CHECKING_KEY, OpenAi, requestBody, Usage } from "../net/openai";

function message(e: unknown): string {
  return e instanceof Error ? e.message : String(e);
}

export class RefineService {
  readonly http: HttpClient;
  private openai: OpenAi;
  private config: RefineConfig;
  private verified = false;

  constructor(http: HttpClient, apiBase: string, config: RefineConfig) {
    this.http = http;
    this.openai = new OpenAi(http, apiBase);
    this.config = config;
  }

  configure(config: RefineConfig): void {
    if (!config.key.equals(this.config.key) || config.model !== this.config.model) {
      this.verified = false;
    }
    this.config = config;
  }

  async run(work: RefineWork, signal: AbortSignal, emit: (e: RefineEvent) => void): Promise<void> {
    const run = work.run;
    if (!this.verified) {
      emit({ t: "progress", run, progress: 0, text: CHECKING_KEY });
      const check = await this.openai.checkKey(this.config.key, this.config.model);
      if (!check.ok) {
        emit({ t: "loaded", run, result: { ok: false, error: check.error } });
        return;
      }
      this.verified = true;
    }
    emit({ t: "loaded", run, result: { ok: true } });
    if (work.noteId === null) {
      return;
    }
    const usage = new Usage();
    const config = this.config;
    const openai = this.openai;
    const model: RefineModel = {
      name: config.model,
      isInstalled: () => Promise.resolve(true),
      load: () => Promise.resolve(),
      remove: () => Promise.resolve(),
      complete: async (messages: ChatMessage[], onDelta: (delta: string) => void, abort: AbortSignal): Promise<string> => {
        const done = await openai.complete(config.key, requestBody(messages, config.model, config.effort), onDelta, abort);
        if (!done.ok) {
          throw new Error(done.error);
        }
        usage.add(config.model, done.data.tokens);
        return done.data.text;
      },
    };
    try {
      const text = await refineMarkdown(model, work.source, { title: work.title, selection: work.selection, signal });
      emit({ t: "finished", run, result: { ok: true, data: text }, usage });
    } catch (e) {
      emit({ t: "finished", run, result: { ok: false, error: message(e) }, usage });
    }
  }
}

export class RefineHandle {
  private queue: Promise<void> = Promise.resolve();
  private aborts = new Map<number, AbortController>();

  constructor(
    private service: RefineService,
    private emit: (e: RefineEvent) => void,
  ) {}

  handle(request: RefineRequest): void {
    if (request.t === "run") {
      const abort = new AbortController();
      this.aborts.set(request.work.run, abort);
      const work = request.work;
      this.queue = this.queue.then(async () => {
        await this.service.run(work, abort.signal, this.emit);
        this.aborts.delete(work.run);
      });
    } else if (request.t === "cancel") {
      this.aborts.get(request.run)?.abort();
    } else {
      const config = request.config;
      this.queue = this.queue.then(() => this.service.configure(config));
    }
  }

  idle(): Promise<void> {
    return this.queue;
  }
}
