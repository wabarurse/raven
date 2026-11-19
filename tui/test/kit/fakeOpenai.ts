import { arr, isObject, parseJson, str, type Json } from "./json";

export const KNOWN_MODEL = "gpt-6-luna";

export class OpenAiCall {
  constructor(
    readonly method: string,
    readonly path: string,
    readonly authorization: string | null,
    readonly body: Json,
  ) {}

  isCompletion(): boolean {
    return this.method === "POST" && this.path === "/v1/responses";
  }

  apiKey(): string | null {
    return this.authorization !== null && this.authorization.startsWith("Bearer ") ? this.authorization.slice(7) : null;
  }

  instructions(): string {
    return str(this.body, "instructions");
  }

  roles(): string[] {
    return arr(this.body, "input").map((t) => str(t, "role"));
  }

  prompt(): string {
    const turns = arr(this.body, "input");
    return str(turns[turns.length - 1], "content");
  }
}

const REASONS: Record<number, string> = { 200: "OK", 401: "Unauthorized", 404: "Not Found", 429: "Too Many Requests", 500: "Internal Server Error", 503: "Service Unavailable" };

function json(status: number, body: string): Response {
  return new Response(body, { status, statusText: REASONS[status] ?? "Status", headers: { "Content-Type": "application/json", Connection: "close" } });
}

function errorBody(message: string, kind: string, code: string): string {
  return JSON.stringify({ error: { message, type: kind, param: null, code } });
}

export class FakeOpenAi {
  private server: ReturnType<typeof Bun.serve>;
  private callsMade: OpenAiCall[] = [];
  private replies: string[] = [];
  private refused: string[] = [];
  private models = [KNOWN_MODEL];
  private held = false;
  private holders: (() => void)[] = [];
  private waitingNow = 0;
  private usage: [number, number, number] = [1712, 0, 1540];
  private failing: [number, string] | null = null;
  private failingChecks: [number, string] | null = null;
  private ending: string | null | undefined = undefined;

  static start(): FakeOpenAi {
    return new FakeOpenAi();
  }

  private constructor() {
    this.server = Bun.serve({ hostname: "127.0.0.1", port: 0, fetch: (req) => this.serve(req) });
  }

  url(): string {
    return `http://127.0.0.1:${String(this.server.port)}`;
  }

  stop(): void {
    this.release();
    void this.server.stop(true);
  }

  reply(text: string): void {
    this.replies.push(text);
  }

  refuseKey(key: string): void {
    this.refused.push(key);
  }

  addModel(model: string): void {
    this.models.push(model);
  }

  setUsage(input: number, cached: number, output: number): void {
    this.usage = [input, cached, output];
  }

  failCompletions(failure: [number, string] | null): void {
    this.failing = failure;
  }

  failChecks(failure: [number, string] | null): void {
    this.failingChecks = failure;
  }

  endStreamsWith(ending: string | null | undefined): void {
    this.ending = ending;
  }

  hold(): void {
    this.held = true;
  }

  release(): void {
    this.held = false;
    for (const h of this.holders.splice(0)) {
      h();
    }
  }

  waiting(): number {
    return this.waitingNow;
  }

  async waitFor(what: string, ready: (openai: FakeOpenAi) => boolean): Promise<void> {
    const deadline = Date.now() + 20_000;
    while (!ready(this)) {
      if (Date.now() > deadline) {
        throw new Error(`timed out waiting for ${what}`);
      }
      await Bun.sleep(10);
    }
  }

  calls(): OpenAiCall[] {
    return [...this.callsMade];
  }

  completions(): OpenAiCall[] {
    return this.calls().filter((c) => c.isCompletion());
  }

  checks(): OpenAiCall[] {
    return this.calls().filter((c) => c.method === "GET" && c.path.startsWith("/v1/models/"));
  }

  private async serve(req: Request): Promise<Response> {
    const url = new URL(req.url);
    const text = await req.text();
    const call = new OpenAiCall(req.method, url.pathname, req.headers.get("authorization"), text === "" ? null : parseJson(text));
    this.callsMade.push(call);
    this.waitingNow += 1;
    while (this.held) {
      await new Promise<void>((resolve) => this.holders.push(resolve));
    }
    this.waitingNow -= 1;
    const key = call.apiKey();
    if (key === null || key === "" || this.refused.includes(key)) {
      return json(401, errorBody("Incorrect API key provided. You can find your API key at https://platform.openai.com/account/api-keys.", "invalid_request_error", "invalid_api_key"));
    }
    const unknown = (model: string): string => errorBody(`The model \`${model}\` does not exist or you do not have access to it.`, "invalid_request_error", "model_not_found");
    if (call.method === "GET" && call.path.startsWith("/v1/models/")) {
      const model = call.path.slice("/v1/models/".length);
      if (this.failingChecks !== null) {
        return json(this.failingChecks[0], this.failingChecks[1]);
      }
      return this.models.includes(model) ? json(200, JSON.stringify({ id: model, object: "model", created: 1_758_000_000, owned_by: "openai" })) : json(404, unknown(model));
    }
    if (call.method === "POST" && call.path === "/v1/responses") {
      const model = str(call.body, "model");
      if (this.failing !== null) {
        return json(this.failing[0], this.failing[1]);
      }
      if (!this.models.includes(model)) {
        return json(404, unknown(model));
      }
      return this.stream(model, this.replies.shift() ?? "");
    }
    return json(404, errorBody("Not found", "invalid_request_error", "unknown_url"));
  }

  private stream(model: string, text: string): Response {
    const [input, cached, output] = this.usage;
    const events: Json[] = [
      { type: "response.created", response: { id: "resp_fake", model, status: "in_progress" } },
      { type: "response.in_progress", response: { id: "resp_fake", status: "in_progress" } },
    ];
    const chars = [...text];
    for (let i = 0; i < chars.length; i += 6) {
      events.push({ type: "response.output_text.delta", item_id: "msg_fake", output_index: 0, content_index: 0, delta: chars.slice(i, i + 6).join("") });
    }
    events.push({ type: "response.output_text.done", item_id: "msg_fake", text });
    if (this.ending === undefined) {
      events.push({ type: "response.completed", response: { id: "resp_fake", model, status: "completed", usage: { input_tokens: input, input_tokens_details: { cached_tokens: cached }, output_tokens: output, output_tokens_details: { reasoning_tokens: 0 }, total_tokens: input + output } } });
    } else if (this.ending !== null) {
      events.push(parseJson(this.ending));
    }
    const body = events
      .map((event, sequence) => {
        const withSeq = isObject(event) ? { ...event, sequence_number: sequence } : event;
        return `event: ${str(event, "type")}\ndata: ${JSON.stringify(withSeq)}\n\n`;
      })
      .join("");
    return new Response(body, { status: 200, headers: { "Content-Type": "text/event-stream", "Cache-Control": "no-cache", Connection: "close" } });
  }
}

