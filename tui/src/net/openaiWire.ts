import { err, ok, type Result } from "../result";

export function at(value: unknown, ...path: string[]): unknown {
  let cur: unknown = value;
  for (const key of path) {
    if (typeof cur !== "object" || cur === null || Array.isArray(cur)) {
      return undefined;
    }
    const d = Object.getOwnPropertyDescriptor(cur, key);
    const next: unknown = d === undefined ? undefined : d.value;
    cur = next;
  }
  return cur;
}

function text(value: unknown): string | null {
  return typeof value === "string" && value.length > 0 ? value : null;
}

function count(value: unknown): number {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 ? value : 0;
}

function parse(data: string): { ok: true; value: unknown } | { ok: false } {
  try {
    const value: unknown = JSON.parse(data);
    return { ok: true, value };
  } catch {
    return { ok: false };
  }
}

export class SseData {
  private buf: Uint8Array = new Uint8Array(0);

  push(chunk: Uint8Array): string[] {
    const merged = new Uint8Array(this.buf.length + chunk.length);
    merged.set(this.buf, 0);
    merged.set(chunk, this.buf.length);
    this.buf = merged;
    const out: string[] = [];
    for (;;) {
      const nl = this.buf.indexOf(10);
      if (nl < 0) {
        break;
      }
      const line = new TextDecoder().decode(this.buf.slice(0, nl)).replace(/\r+$/, "");
      this.buf = this.buf.slice(nl + 1);
      if (line.startsWith("data:")) {
        out.push(line.slice(5).trimStart());
      }
    }
    return out;
  }
}

export type Tokens = { input: number; cached: number; output: number };

export type Event = { t: "text"; text: string } | { t: "completed"; tokens: Tokens } | { t: "nothing" };

export const OUT_OF_CREDIT = "the openai account is out of credit.";
export const RATE_LIMITED = "openai's rate limit was hit — try again in a moment.";
export const UNAVAILABLE = "openai is having trouble — try again in a moment.";
export const REJECTED_KEY = "openai did not accept that api key.";
export const DECLINED = "openai declined to rewrite this note.";
export const CUT_SHORT = "the answer was cut short — the note is too long for one rewrite.";
export const UNFINISHED = "the connection to openai dropped before the answer was finished.";

export function cannotUse(model: string): string {
  return `this key cannot use ${model}.`;
}

function errorFields(value: unknown): { message: string | null; kind: string | null; code: string | null } {
  const inner = at(value, "error");
  const e = typeof inner === "object" && inner !== null && !Array.isArray(inner) ? inner : value;
  return { message: text(at(e, "message")), kind: text(at(e, "type")), code: text(at(e, "code")) };
}

export function apiError(status: number, body: string, model: string): string {
  const p = parse(body);
  const { message, kind, code } = errorFields(p.ok ? p.value : null);
  const quota = kind === "insufficient_quota" || code === "insufficient_quota";
  if (status === 401) {
    return REJECTED_KEY;
  }
  if (status === 403) {
    return message !== null ? `openai refused the request: ${message}` : "openai refused the request (http 403).";
  }
  if (status === 404) {
    return cannotUse(model);
  }
  if (status === 429) {
    return quota ? OUT_OF_CREDIT : RATE_LIMITED;
  }
  if (status >= 500 && status <= 599) {
    return UNAVAILABLE;
  }
  return message ?? `openai answered http ${String(status)}.`;
}

function streamError(value: unknown, fallback: string): string {
  const { message, kind, code } = errorFields(value);
  const said = (name: string): boolean => kind === name || code === name;
  if (said("insufficient_quota")) {
    return OUT_OF_CREDIT;
  }
  if (said("rate_limit_exceeded")) {
    return RATE_LIMITED;
  }
  if (said("server_error")) {
    return UNAVAILABLE;
  }
  return message ?? fallback;
}

export function parseEvent(data: string): Result<Event, string> {
  const p = parse(data);
  if (!p.ok) {
    return ok({ t: "nothing" });
  }
  const event = p.value;
  const kind = at(event, "type");
  if (kind === "response.output_text.delta") {
    const delta = text(at(event, "delta"));
    return ok(delta === null ? { t: "nothing" } : { t: "text", text: delta });
  }
  if (kind === "response.completed") {
    return ok({
      t: "completed",
      tokens: {
        input: count(at(event, "response", "usage", "input_tokens")),
        cached: count(at(event, "response", "usage", "input_tokens_details", "cached_tokens")),
        output: count(at(event, "response", "usage", "output_tokens")),
      },
    });
  }
  if (kind === "response.refusal.done") {
    return err(DECLINED);
  }
  if (kind === "response.incomplete") {
    const reason = at(event, "response", "incomplete_details", "reason");
    if (reason === "content_filter") {
      return err(DECLINED);
    }
    if (typeof reason !== "string" || reason === "max_output_tokens") {
      return err(CUT_SHORT);
    }
    return err(`the answer was cut short (${reason}).`);
  }
  if (kind === "response.failed") {
    const failure = at(event, "response", "error") ?? null;
    return err(streamError(failure, "openai could not finish the answer."));
  }
  if (kind === "error") {
    return err(streamError(event, "openai reported an error."));
  }
  return ok({ t: "nothing" });
}

export const PRICED_MODEL = "gpt-6-luna";
const NANO_IN = 100;
const NANO_CACHED = 10;
const NANO_OUT = 500;
export const LONG_PROMPT = 272_000;

export function costNanos(model: string, tokens: Tokens): number | null {
  if (model !== PRICED_MODEL) {
    return null;
  }
  const cached = Math.min(tokens.cached, tokens.input);
  const input = (tokens.input - cached) * NANO_IN + cached * NANO_CACHED;
  const output = tokens.output * NANO_OUT;
  return tokens.input > LONG_PROMPT ? input * 2 + Math.floor((output * 3) / 2) : input + output;
}

export function grouped(n: number): string {
  const digits = String(n);
  let out = "";
  for (let i = 0; i < digits.length; i++) {
    if (i > 0 && (digits.length - i) % 3 === 0) {
      out += " ";
    }
    out += digits.charAt(i);
  }
  return out;
}

export function usageLine(model: string, tokens: Tokens, nanos: number | null): string {
  let line = `${model} · ${grouped(tokens.input)} in`;
  if (tokens.cached > 0) {
    line += ` (${grouped(tokens.cached)} cached)`;
  }
  line += ` · ${grouped(tokens.output)} out`;
  if (nanos !== null) {
    line += ` · $${(nanos / 1e9).toFixed(4)}`;
  }
  return line;
}
