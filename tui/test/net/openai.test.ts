import { expect, test } from "bun:test";
import { refineMessages, REFINE_SYSTEM_PROMPT } from "../../../shared/notesEngine/src/refine";
import { HttpClient, policyFromEnv } from "../../src/net/guard";
import { API_BASE, apiBase, CANCELLED, DEFAULT_EFFORT, MODEL_ID, NO_KEY, OpenAi, requestBody, Usage } from "../../src/net/openai";
import {
  apiError,
  costNanos,
  CUT_SHORT,
  DECLINED,
  grouped,
  LONG_PROMPT,
  OUT_OF_CREDIT,
  parseEvent,
  RATE_LIMITED,
  REJECTED_KEY,
  SseData,
  UNAVAILABLE,
  UNFINISHED,
  usageLine,
} from "../../src/net/openaiWire";
import { Secret } from "../../src/store/settings";

const KEY = "sk-proj-test-0123456789";
const enc = (s: string): Uint8Array => new TextEncoder().encode(s);

test("sse data survives split lines and split characters", () => {
  const sse = new SseData();
  expect(sse.push(enc('event: ping\ndata: {"a":1}\r\n'))).toEqual(['{"a":1}']);
  const bytes = enc('data: {"t":"caf\u00e9"}\n');
  expect(sse.push(bytes.slice(0, 14))).toEqual([]);
  expect(sse.push(bytes.slice(14))).toEqual(['{"t":"caf\u00e9"}']);
  expect(sse.push(enc("data: one\ndata:two\n\ndat"))).toEqual(["one", "two"]);
  expect(sse.push(enc("a: three\n"))).toEqual(["three"]);
});

test("events yield text, usage or errors", () => {
  expect(parseEvent(`{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"## Plan","sequence_number":3}`)).toEqual({ ok: true, data: { t: "text", text: "## Plan" } });
  expect(parseEvent(`{"type":"response.output_text.delta","delta":""}`)).toEqual({ ok: true, data: { t: "nothing" } });
  expect(parseEvent(`{"type":"response.created","response":{"id":"r"}}`)).toEqual({ ok: true, data: { t: "nothing" } });
  expect(parseEvent(`{"type":"response.output_text.done","text":"x"}`)).toEqual({ ok: true, data: { t: "nothing" } });
  expect(
    parseEvent(`{"type":"response.completed","response":{"usage":{"input_tokens":12431,"input_tokens_details":{"cached_tokens":8000},"output_tokens":2210,"output_tokens_details":{"reasoning_tokens":64}}}}`),
  ).toEqual({ ok: true, data: { t: "completed", tokens: { input: 12431, cached: 8000, output: 2210 } } });
  expect(parseEvent(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}`)).toEqual({ ok: false, error: CUT_SHORT });
  expect(parseEvent(`{"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}`)).toEqual({ ok: false, error: DECLINED });
  expect(parseEvent(`{"type":"response.refusal.done","refusal":"no"}`)).toEqual({ ok: false, error: DECLINED });
  expect(parseEvent(`{"type":"response.failed","response":{"error":{"code":"server_error","message":"boom"}}}`)).toEqual({ ok: false, error: UNAVAILABLE });
  expect(parseEvent(`{"type":"response.failed","response":{"error":{"code":"invalid_prompt","message":"bad prompt"}}}`)).toEqual({ ok: false, error: "bad prompt" });
  expect(parseEvent(`{"type":"error","code":"rate_limit_exceeded","message":"slow down","param":null}`)).toEqual({ ok: false, error: RATE_LIMITED });
  expect(parseEvent(`{"type":"error","code":"insufficient_quota","message":"quota"}`)).toEqual({ ok: false, error: OUT_OF_CREDIT });
  expect(parseEvent(`{"type":"error","message":"odd"}`)).toEqual({ ok: false, error: "odd" });
  expect(parseEvent("[DONE]")).toEqual({ ok: true, data: { t: "nothing" } });
});

test("api errors say what to do", () => {
  const body = (kind: string, code: string): string => `{"error":{"message":"m-${kind}","type":"${kind}","param":null,"code":"${code}"}}`;
  const model = "gpt-6-luna";
  expect(apiError(401, body("invalid_request_error", "invalid_api_key"), model)).toBe(REJECTED_KEY);
  expect(apiError(404, body("invalid_request_error", "model_not_found"), model)).toBe("this key cannot use gpt-6-luna.");
  expect(apiError(429, body("insufficient_quota", "insufficient_quota"), model)).toBe(OUT_OF_CREDIT);
  expect(apiError(429, body("requests", "rate_limit_exceeded"), model)).toBe(RATE_LIMITED);
  expect(apiError(429, "", model)).toBe(RATE_LIMITED);
  expect(apiError(500, "not json", model)).toBe(UNAVAILABLE);
  expect(apiError(503, "", model)).toBe(UNAVAILABLE);
  expect(apiError(403, body("permission", "unsupported_country"), model)).toBe("openai refused the request: m-permission");
  expect(apiError(400, body("invalid_request_error", "x"), model)).toBe("m-invalid_request_error");
  expect(apiError(400, "", model)).toBe("openai answered http 400.");
});

test("the usage line prices the call", () => {
  const tokens = { input: 12_431, cached: 8_000, output: 2_210 };
  expect(costNanos("gpt-6-luna", tokens)).toBe(1_628_100);
  expect(usageLine("gpt-6-luna", tokens, costNanos("gpt-6-luna", tokens))).toBe("gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016");
  const plainTokens = { input: 1712, cached: 0, output: 1540 };
  expect(usageLine("gpt-6-luna", plainTokens, costNanos("gpt-6-luna", plainTokens))).toBe("gpt-6-luna · 1 712 in · 1 540 out · $0.0009");
  expect(costNanos("gpt-6-sol", plainTokens)).toBeNull();
  expect(usageLine("gpt-6-sol", plainTokens, null)).toBe("gpt-6-sol · 1 712 in · 1 540 out");
  expect(costNanos("gpt-6-luna", { input: 300_000, cached: 0, output: 1_000 })).toBe(300_000 * 100 * 2 + (1_000 * 500 * 3) / 2);
  expect(costNanos("gpt-6-luna", { input: LONG_PROMPT, cached: 0, output: 0 })).toBe(LONG_PROMPT * 100);
  expect(grouped(0)).toBe("0");
  expect(grouped(999)).toBe("999");
  expect(grouped(1_000)).toBe("1 000");
  expect(grouped(1_234_567)).toBe("1 234 567");
});

test("the body is the responses request of plan section 5", () => {
  const messages = refineMessages("met w/ sam", 1, 1, false);
  const body = requestBody(messages, MODEL_ID, DEFAULT_EFFORT);
  expect(Object.keys(body)).toEqual(["model", "instructions", "input", "reasoning", "max_output_tokens", "store", "stream"]);
  expect(body.model).toBe("gpt-6-luna");
  expect(body.instructions).toBe(REFINE_SYSTEM_PROMPT);
  expect(body.input).toEqual([{ role: "user", content: messages[1]?.content ?? "" }]);
  expect(body.reasoning).toEqual({ effort: "low" });
  expect(body.max_output_tokens).toBe(16_000);
  expect(body.store).toBe(false);
  expect(body.stream).toBe(true);
  expect("temperature" in body).toBe(false);
  const turnsOnly = requestBody(messages.slice(1), "gpt-6-sol", "none");
  expect("instructions" in turnsOnly).toBe(false);
  expect([turnsOnly.model, turnsOnly.reasoning.effort]).toEqual(["gpt-6-sol", "none"]);
});

test("a test server must be loopback or it is ignored", () => {
  expect(apiBase(null)).toBe(API_BASE);
  expect(apiBase("  ")).toBe(API_BASE);
  expect(apiBase("http://127.0.0.1:4010/")).toBe("http://127.0.0.1:4010");
  expect(apiBase("http://localhost:4010")).toBe("http://localhost:4010");
  for (const elsewhere of ["https://api.openai.com", "https://example.com", "http://localhost.example.com", "http://10.0.0.2:4010"]) {
    expect(apiBase(elsewhere)).toBe(API_BASE);
  }
});

test("usage adds up and prices each response", () => {
  const usage = new Usage();
  usage.add(MODEL_ID, { input: 1712, cached: 0, output: 1540 });
  usage.add(MODEL_ID, { input: 1000, cached: 500, output: 10 });
  expect(usage.tokens).toEqual({ input: 2712, cached: 500, output: 1550 });
  expect(usage.responses).toBe(2);
  expect(usage.nanos).toBe(1712 * 100 + 1540 * 500 + 500 * 100 + 500 * 10 + 10 * 500);
  expect(usage.line()).toBe("gpt-6-luna · 2 712 in (500 cached) · 1 550 out · $0.0010");
  const other = new Usage();
  other.add("gpt-6-sol", { input: 1, cached: 0, output: 1 });
  expect(other.line()).toBe("gpt-6-sol · 1 in · 1 out");
});

type Served = { origin: string; request: Promise<string>; stop: () => void };

function serveOnce(response: string, holdOpen = false): Served {
  let resolveRequest: (s: string) => void = () => undefined;
  const request = new Promise<string>((resolve) => {
    resolveRequest = resolve;
  });
  let buf = "";
  let answered = false;
  const server = Bun.listen<undefined>({
    hostname: "127.0.0.1",
    port: 0,
    socket: {
      data: (socket, chunk) => {
        if (answered) {
          return;
        }
        buf += new TextDecoder().decode(chunk);
        const split = buf.indexOf("\r\n\r\n");
        if (split < 0) {
          return;
        }
        const head = buf.slice(0, split);
        const m = /content-length:\s*(\d+)/i.exec(head);
        const length = m === null ? 0 : parseInt(m[1] ?? "0", 10);
        if (enc(buf.slice(split + 4)).length < length) {
          return;
        }
        answered = true;
        resolveRequest(buf);
        socket.write(response);
        if (!holdOpen) {
          socket.end();
        }
      },
    },
  });
  return { origin: `http://127.0.0.1:${String(server.port)}`, request, stop: () => server.stop(true) };
}

function sse(events: string[]): string {
  const body = events.map((e) => `event: x\ndata: ${e}\n\n`).join("");
  return `HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n${body}`;
}

function client(origin: string): OpenAi {
  return new OpenAi(new HttpClient("loopbackOnly"), origin);
}

const never = new AbortController().signal;

test("the real api is refused under the guard before any socket", async () => {
  expect(policyFromEnv()).toBe("loopbackOnly");
  const http = new HttpClient(policyFromEnv());
  const openai = new OpenAi(http, apiBase(null));
  const key = new Secret("sk-proj-never-sent");
  const body = requestBody(refineMessages("text", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
  const check = await openai.checkKey(key, MODEL_ID);
  const complete = await openai.complete(key, body, () => undefined, never);
  expect(check).toEqual({ ok: false, error: "could not reach openai: blocked a request to https://api.openai.com/v1/models/gpt-6-luna: this run may only reach loopback" });
  expect(complete).toEqual({ ok: false, error: "could not reach openai: blocked a request to https://api.openai.com/v1/responses: this run may only reach loopback" });
  expect(http.requests()).toBe(0);
  expect(http.blocked()).toEqual(["https://api.openai.com/v1/models/gpt-6-luna", "https://api.openai.com/v1/responses"]);
});

test("a completion streams its deltas and counts its tokens", async () => {
  const s = serveOnce(
    sse([
      `{"type":"response.created","response":{"id":"resp_1","status":"in_progress"}}`,
      `{"type":"response.output_text.delta","delta":"## Pl"}`,
      `{"type":"response.reasoning_summary_text.delta","delta":"hm"}`,
      `{"type":"response.output_text.delta","delta":"an"}`,
      `{"type":"response.output_text.done","text":"## Plan"}`,
      `{"type":"response.completed","response":{"usage":{"input_tokens":1712,"input_tokens_details":{"cached_tokens":0},"output_tokens":1540}}}`,
    ]),
  );
  const body = requestBody(refineMessages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
  const deltas: string[] = [];
  const done = await client(s.origin).complete(new Secret(KEY), body, (d) => deltas.push(d), never);
  expect(done).toEqual({ ok: true, data: { text: "## Plan", tokens: { input: 1712, cached: 0, output: 1540 } } });
  expect(deltas).toEqual(["## Pl", "an"]);
  const request = await s.request;
  const split = request.indexOf("\r\n\r\n");
  const head = request.slice(0, split).toLowerCase();
  const sent = request.slice(split + 4);
  expect(head.startsWith("post /v1/responses http/1.1")).toBe(true);
  expect(head).toContain(`authorization: bearer ${KEY.toLowerCase()}`);
  expect(head).toContain("content-type: application/json");
  expect(head).toContain("accept: text/event-stream");
  expect(head.includes("x-api-key") || head.includes("anthropic")).toBe(false);
  expect(JSON.parse(sent)).toEqual(JSON.parse(JSON.stringify(body)));
  expect(sent).not.toContain(KEY);
  s.stop();
});

test("a stream that ends before completed is an error", async () => {
  const s = serveOnce(sse([`{"type":"response.output_text.delta","delta":"## half"}`]));
  const body = requestBody(refineMessages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
  expect(await client(s.origin).complete(new Secret(KEY), body, () => undefined, never)).toEqual({ ok: false, error: UNFINISHED });
  s.stop();
});

test("errors say what to do", async () => {
  const answer = (status: string, body: string): string => `HTTP/1.1 ${status}\r\nContent-Length: ${String(enc(body).length)}\r\nConnection: close\r\n\r\n${body}`;
  const key = new Secret(KEY);
  const body = requestBody(refineMessages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
  let s = serveOnce(answer("401 Unauthorized", `{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}`));
  expect(await client(s.origin).checkKey(key, MODEL_ID)).toEqual({ ok: false, error: REJECTED_KEY });
  const request = await s.request;
  expect(request.startsWith("GET /v1/models/gpt-6-luna HTTP/1.1")).toBe(true);
  expect(request.toLowerCase()).toContain("authorization: bearer sk-proj-test");
  s.stop();
  s = serveOnce(answer("404 Not Found", `{"error":{"message":"The model \`gpt-6-luna\` does not exist","type":"invalid_request_error","code":"model_not_found"}}`));
  expect(await client(s.origin).checkKey(key, MODEL_ID)).toEqual({ ok: false, error: "this key cannot use gpt-6-luna." });
  s.stop();
  s = serveOnce(answer("200 OK", `{"id":"gpt-6-luna","object":"model"}`));
  expect(await client(s.origin).checkKey(key, MODEL_ID)).toEqual({ ok: true, data: null });
  s.stop();
  const cases: Array<[string, string, string]> = [
    ["429 Too Many Requests", `{"error":{"type":"insufficient_quota","code":"insufficient_quota","message":"q"}}`, OUT_OF_CREDIT],
    ["429 Too Many Requests", `{"error":{"type":"requests","code":"rate_limit_exceeded","message":"r"}}`, RATE_LIMITED],
    ["500 Internal Server Error", "", UNAVAILABLE],
    ["502 Bad Gateway", "<html>", UNAVAILABLE],
  ];
  for (const [status, b, sentence] of cases) {
    const one = serveOnce(answer(status, b));
    expect(await client(one.origin).complete(key, body, () => undefined, never)).toEqual({ ok: false, error: sentence });
    one.stop();
  }
  const closed = Bun.listen<undefined>({ hostname: "127.0.0.1", port: 0, socket: { data: () => undefined } });
  const origin = `http://127.0.0.1:${String(closed.port)}`;
  closed.stop(true);
  const unreachable = await client(origin).checkKey(key, MODEL_ID);
  if (unreachable.ok) {
    throw new Error("down");
  }
  expect(unreachable.error.startsWith("could not reach openai: ")).toBe(true);
  expect(unreachable.error.includes("sk-proj") || unreachable.error.includes("127.0.0.1")).toBe(false);
  const down = await client(origin).complete(key, body, () => undefined, never);
  expect(!down.ok && down.error.startsWith("could not reach openai: ")).toBe(true);
  expect(await client(origin).checkKey(new Secret(""), MODEL_ID)).toEqual({ ok: false, error: NO_KEY });
  expect(await client(origin).complete(new Secret(""), body, () => undefined, never)).toEqual({ ok: false, error: NO_KEY });
});

test("a cancelled completion stops without waiting for the stream", async () => {
  const s = serveOnce(sse([`{"type":"response.output_text.delta","delta":"one"}`]), true);
  const body = requestBody(refineMessages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
  const ctl = new AbortController();
  const began = Date.now();
  const result = await client(s.origin).complete(new Secret(KEY), body, () => ctl.abort(), ctl.signal);
  expect(result).toEqual({ ok: false, error: CANCELLED });
  expect(Date.now() - began).toBeLessThan(5000);
  s.stop();
});
