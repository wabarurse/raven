import type { ChatMessage } from "../../../shared/notesEngine/src/refine";
import { err, ok, type Result } from "../result";
import { Secret } from "../store/settings";
import { HttpClient, netErrorText } from "./guard";
import { apiError, costNanos, parseEvent, SseData, UNFINISHED, usageLine, type Tokens } from "./openaiWire";
import { isLoopbackUrl } from "./server";

export const API_BASE = "https://api.openai.com";
export const MODEL_ID = "gpt-6-luna";
export const DEFAULT_EFFORT = "low";
export const MAX_OUTPUT_TOKENS = 16_000;
export const NO_KEY = "add openai_api_key to ~/.raven/settings.toml (:settings).";
export const CHECKING_KEY = "checking your api key…";
export const CANCELLED = "cancelled";
export const TEST_URL_ENV = "RAVEN_TEST_OPENAI_URL";
export const KEY_ENV = "OPENAI_API_KEY";
const CHECK_TIMEOUT_MS = 20_000;
const STREAM_IDLE_MS = 120_000;

export function apiBase(testUrl: string | null): string {
  const t = testUrl === null ? "" : testUrl.trim();
  if (t.length > 0 && isLoopbackUrl(t)) {
    return t.replace(/\/+$/, "");
  }
  return API_BASE;
}

export type RequestBody = {
  model: string;
  instructions?: string;
  input: Array<{ role: string; content: string }>;
  reasoning: { effort: string };
  max_output_tokens: number;
  store: boolean;
  stream: boolean;
};

export function requestBody(messages: ChatMessage[], model: string, effort: string): RequestBody {
  const instructions = messages
    .filter((m) => m.role === "system")
    .map((m) => m.content)
    .join("\n\n");
  const input = messages.filter((m) => m.role !== "system").map((m) => ({ role: m.role, content: m.content }));
  const head: { model: string; instructions?: string } = instructions.length > 0 ? { model, instructions } : { model };
  return { ...head, input, reasoning: { effort }, max_output_tokens: MAX_OUTPUT_TOKENS, store: false, stream: true };
}

export class Usage {
  model = "";
  tokens: Tokens = { input: 0, cached: 0, output: 0 };
  nanos: number | null = null;
  responses = 0;

  add(model: string, tokens: Tokens): void {
    const cost = costNanos(model, tokens);
    if (this.responses === 0) {
      this.nanos = cost;
    } else if (this.nanos !== null && cost !== null) {
      this.nanos += cost;
    } else {
      this.nanos = null;
    }
    this.model = model;
    this.tokens = { input: this.tokens.input + tokens.input, cached: this.tokens.cached + tokens.cached, output: this.tokens.output + tokens.output };
    this.responses += 1;
  }

  line(): string {
    return usageLine(this.model, this.tokens, this.nanos);
  }
}

export type Completion = { text: string; tokens: Tokens };

function plain(message: string): string {
  return message.replace(/https?:\/\/\S+/g, "").replace(/\s+/g, " ").trim();
}

export class OpenAi {
  readonly http: HttpClient;
  readonly apiBase: string;

  constructor(http: HttpClient, base: string) {
    this.http = http;
    this.apiBase = base.replace(/\/+$/, "");
  }

  private async send(method: string, path: string, key: Secret, headers: Record<string, string>, body: string | undefined, timeoutMs: number, signal: AbortSignal | undefined): Promise<Result<Response, string>> {
    const url = `${this.apiBase}${path}`;
    const r = await this.http.request(url, { method, headers: { ...headers, authorization: `Bearer ${key.expose()}` }, body, timeoutMs, signal });
    if (!r.ok) {
      if (r.error.t === "guard") {
        return err(`could not reach openai: ${netErrorText(r.error.error)}`);
      }
      if (signal !== undefined && signal.aborted) {
        return err(CANCELLED);
      }
      return err(`could not reach openai: ${plain(r.error.message)}`);
    }
    return ok(r.data);
  }

  async checkKey(key: Secret, model: string): Promise<Result<null, string>> {
    if (key.isEmpty()) {
      return err(NO_KEY);
    }
    const r = await this.send("GET", `/v1/models/${model}`, key, {}, undefined, CHECK_TIMEOUT_MS, undefined);
    if (!r.ok) {
      return r;
    }
    if (r.data.ok) {
      await r.data.body?.cancel();
      return ok(null);
    }
    const body = await r.data.text().catch(() => "");
    return err(apiError(r.data.status, body, model));
  }

  async complete(key: Secret, body: RequestBody, onDelta: (text: string) => void, signal: AbortSignal): Promise<Result<Completion, string>> {
    if (key.isEmpty()) {
      return err(NO_KEY);
    }
    if (signal.aborted) {
      return err(CANCELLED);
    }
    const r = await this.send("POST", "/v1/responses", key, { "content-type": "application/json", accept: "text/event-stream" }, JSON.stringify(body), 0, signal);
    if (!r.ok) {
      return r;
    }
    const response = r.data;
    if (!response.ok) {
      const text = await response.text().catch(() => "");
      return err(apiError(response.status, text, body.model));
    }
    const stream = response.body;
    if (stream === null) {
      return err(UNFINISHED);
    }
    const reader = stream.getReader();
    const lines = new SseData();
    let reply = "";
    const cancelled = new Promise<"cancelled">((resolve) => {
      if (signal.aborted) {
        resolve("cancelled");
      }
      signal.addEventListener("abort", () => resolve("cancelled"), { once: true });
    });
    try {
      for (;;) {
        let timer: ReturnType<typeof setTimeout> | undefined;
        const idle = new Promise<"idle">((resolve) => {
          timer = setTimeout(() => resolve("idle"), STREAM_IDLE_MS);
        });
        const next = await Promise.race([reader.read().catch((e: unknown) => ({ failed: e instanceof Error ? e.message : String(e) })), cancelled, idle]);
        clearTimeout(timer);
        if (next === "cancelled" || signal.aborted) {
          return err(CANCELLED);
        }
        if (next === "idle") {
          return err("the connection to openai dropped: nothing arrived.");
        }
        if ("failed" in next) {
          return err(`the connection to openai dropped: ${plain(next.failed)}`);
        }
        if (next.done) {
          return err(UNFINISHED);
        }
        for (const data of lines.push(next.value)) {
          const ev = parseEvent(data);
          if (!ev.ok) {
            return ev;
          }
          if (ev.data.t === "text") {
            reply += ev.data.text;
            onDelta(ev.data.text);
            if (signal.aborted) {
              return err(CANCELLED);
            }
          } else if (ev.data.t === "completed") {
            return ok({ text: reply, tokens: ev.data.tokens });
          }
        }
      }
    } finally {
      await reader.cancel().catch(() => undefined);
    }
  }
}

