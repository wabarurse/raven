type Json = string | number | boolean | null | Json[] | { [key: string]: Json };
type JsonObject = Record<string, Json>;
type Rect = { x: number; y: number; w: number; h: number };
type Settings = {
  port: number;
  lifetimeMs: number;
  pingMs: number;
  speed: number;
  chunkBytes: number;
  maxAsks: number;
  maxStreams: number;
  maxLines: number;
  maxScriptMs: number;
  queueLimit: number;
};
type AskData = {
  id: string;
  question: string;
  pageNumber: number;
  pageCount: number;
  pageWidth: number;
  pageHeight: number;
  free: Rect[];
  selection: Rect;
  pictureOk: boolean;
};
type Script = (ctx: Context) => Promise<void>;
type Ask = {
  data: AskData;
  lines: string[];
  finished: boolean;
  cancelled: boolean;
  dropAt: number | null;
  resumes: number;
  results: JsonObject[];
  outcome: boolean | null;
  cancelCalls: number;
  forgetOnResume: boolean;
  wake: (() => void)[];
  resultWaiters: Map<string, (value: JsonObject) => void>;
  posts: number;
  startedAt: number;
};
type Context = {
  data: AskData;
  say: (type: string, fields?: JsonObject, delayMs?: number) => Promise<void>;
  draw: (id: string, op: JsonObject, delayMs?: number) => Promise<void>;
  raw: (text: string) => Promise<void>;
  burst: (lines: { type: string; fields?: JsonObject }[]) => Promise<void>;
  drop: () => Promise<void>;
  awaitResult: (id: string, timeoutMs: number) => Promise<JsonObject | null>;
  sleep: (ms: number) => Promise<void>;
  chunked: boolean;
  ask: Ask;
};

const fallback: Script = () => Promise.resolve();
const BODY_LIMIT = 12 * 1024 * 1024;
const PICTURE_LIMIT = 5_000_000;
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function isJson(value: unknown): value is Json {
  if (value === null || typeof value === "string" || typeof value === "number" || typeof value === "boolean") {
    return true;
  }
  if (Array.isArray(value)) {
    return value.every(isJson);
  }
  if (typeof value === "object") {
    return Object.values(value).every(isJson);
  }
  return false;
}

function parseJson(text: string): Json | undefined {
  try {
    const value: unknown = JSON.parse(text);
    return isJson(value) ? value : undefined;
  } catch {
    return undefined;
  }
}

function numberField(object: JsonObject, key: string): number | undefined {
  const value = object[key];
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

function stringField(object: JsonObject, key: string): string | undefined {
  const value = object[key];
  return typeof value === "string" ? value : undefined;
}

function objectField(object: JsonObject, key: string): JsonObject | undefined {
  const value = object[key];
  return isObject(value) ? value : undefined;
}

function rectFrom(value: Json | undefined): Rect | undefined {
  if (value === undefined || !isObject(value)) {
    return undefined;
  }
  const x = numberField(value, "x");
  const y = numberField(value, "y");
  const w = numberField(value, "w");
  const h = numberField(value, "h");
  return x === undefined || y === undefined || w === undefined || h === undefined ? undefined : { x, y, w, h };
}

function pngSize(base64: string): { width: number; height: number } | undefined {
  const bytes = Buffer.from(base64, "base64");
  if (bytes.length < 24 || !PNG_SIGNATURE.every((byte, index) => bytes[index] === byte)) {
    return undefined;
  }
  return { width: bytes.readUInt32BE(16), height: bytes.readUInt32BE(20) };
}

function parseAsk(body: Json): AskData | string {
  if (!isObject(body) || numberField(body, "v") !== 1) {
    return "v must be 1";
  }
  const id = stringField(body, "id");
  const question = stringField(body, "question");
  const page = objectField(body, "page");
  const selection = objectField(body, "selection");
  if (id === undefined || id.length === 0 || id.length > 100 || question === undefined || page === undefined || selection === undefined) {
    return "id, question, page and selection are required";
  }
  const number = numberField(page, "number");
  const count = numberField(page, "count");
  const width = numberField(page, "width");
  const height = numberField(page, "height");
  const box = rectFrom(selection);
  if (number === undefined || count === undefined || width === undefined || height === undefined || box === undefined) {
    return "page and selection are incomplete";
  }
  const freeValue = body.free;
  const free = Array.isArray(freeValue) ? freeValue.flatMap((item) => rectFrom(item) ?? []).slice(0, 5) : [];
  const png = stringField(selection, "png");
  const size = png === undefined ? undefined : pngSize(png);
  const pictureOk = size !== undefined && (png?.length ?? 0) <= PICTURE_LIMIT && Math.max(size.width, size.height) <= 2000;
  return { id, question, pageNumber: number, pageCount: count, pageWidth: width, pageHeight: height, free, selection: box, pictureOk };
}

function freeArea(data: AskData): Rect {
  const first = data.free[0];
  return first ?? { x: 40, y: 40, w: Math.max(data.pageWidth - 80, 100), h: 200 };
}

const scripts: Record<string, Script> = {
  draw: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 300);
    await ctx.draw("d1", { k: "text", x: area.x, y: area.y, size: 22, text: "F = ma", color: "1F6FEB" }, 400);
    await ctx.draw("d2", { k: "arrow", from: [area.x + 90, area.y + 40], to: [ctx.data.selection.x + ctx.data.selection.w / 2, ctx.data.selection.y + ctx.data.selection.h] }, 400);
    await ctx.draw("d3", { k: "rect", x: area.x - 8, y: area.y - 6, w: 110, h: 40 }, 400);
    await ctx.draw("d4", { k: "graph", x: area.x, y: area.y + 70, w: 220, h: 130, xRange: [-6.3, 6.3], yRange: [-2, 2], fns: ["sin(x)", "cos(x)/2"], axes: true }, 500);
    await ctx.draw("d5", { k: "highlight", x: ctx.data.selection.x, y: ctx.data.selection.y, w: ctx.data.selection.w, h: Math.min(ctx.data.selection.h, 30) }, 400);
    await ctx.say("text", { text: "that is newton's second law" }, 200);
    await ctx.say("done", {}, 200);
  },
  burst: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 200);
    await ctx.burst([
      { type: "draw", fields: { id: "b1", op: { k: "text", x: area.x, y: area.y, size: 20, text: "all of this arrives at once" } } },
      { type: "draw", fields: { id: "b2", op: { k: "line", from: [area.x, area.y + 30], to: [area.x + 240, area.y + 30] } } },
      { type: "draw", fields: { id: "b3", op: { k: "ellipse", x: area.x, y: area.y + 50, w: 120, h: 70 } } },
      { type: "draw", fields: { id: "b4", op: { k: "curve", points: [[area.x + 140, area.y + 120], [area.x + 190, area.y + 60], [area.x + 240, area.y + 120]] } } },
      { type: "draw", fields: { id: "b5", op: { k: "graph", x: area.x, y: area.y + 140, w: 200, h: 100, xRange: [-3, 3], yRange: [-1, 5], fns: ["x^2"], axes: true } } },
      { type: "done" },
    ]);
  },
  need: async (ctx) => {
    await ctx.say("start", {}, 200);
    await ctx.say("need", { id: "n1", kind: "page", pages: [Math.max(ctx.data.pageNumber - 1, 1)], width: 800 }, 100);
    const reply = await ctx.awaitResult("n1", 15000);
    const ok = reply !== null && reply.ok === true;
    await ctx.draw("d1", { k: "text", x: 40, y: 60, size: 20, text: ok ? "I looked at the other page" : "that page is not available" }, 300);
    await ctx.say("done", {}, 100);
  },
  overview: async (ctx) => {
    await ctx.say("start", {}, 100);
    await ctx.say("need", { id: "n1", kind: "overview", pages: Array.from({ length: Math.min(ctx.data.pageCount, 12) }, (_, index) => index + 1), width: 1200 }, 100);
    await ctx.awaitResult("n1", 15000);
    await ctx.say("done", {}, 100);
  },
  drop: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.draw("d1", { k: "text", x: area.x, y: area.y, size: 20, text: "before the drop" }, 150);
    await ctx.draw("d2", { k: "line", from: [area.x, area.y + 30], to: [area.x + 200, area.y + 30] }, 150);
    await ctx.drop();
    await ctx.draw("d3", { k: "text", x: area.x, y: area.y + 50, size: 20, text: "after the resume" }, 150);
    await ctx.draw("d4", { k: "rect", x: area.x - 6, y: area.y + 44, w: 200, h: 34 }, 150);
    await ctx.say("done", {}, 100);
  },
  restart: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.draw("d1", { k: "text", x: area.x, y: area.y, size: 20, text: "then the plugin restarted" }, 150);
    await ctx.drop();
    await ctx.say("error", { message: "the plugin restarted while answering" }, 50);
  },
  lost: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.draw("d1", { k: "text", x: area.x, y: area.y, size: 20, text: "this will be lost" }, 150);
    ctx.ask.forgetOnResume = true;
    await ctx.drop();
  },
  error: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.draw("d1", { k: "line", from: [area.x, area.y], to: [area.x + 100, area.y + 40] }, 150);
    await ctx.say("error", { message: "the agent ran out of budget" }, 150);
  },
  slow: async (ctx) => {
    await ctx.say("queued", { ahead: 2 }, 100);
    await ctx.sleep(3500);
    await ctx.say("queued", { ahead: 1 }, 0);
    await ctx.sleep(3500);
    await ctx.say("start", {}, 0);
    await ctx.draw("d1", { k: "text", x: 40, y: 60, size: 20, text: "thanks for waiting" }, 200);
    await ctx.say("done", {}, 100);
  },
  garbage: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 50);
    await ctx.raw("this is not json");
    await ctx.raw("[1,2,3]");
    await ctx.raw('{"t":"ping"}');
    await ctx.say("hologram", { volume: 11 }, 50);
    await ctx.say("text", { text: "unknown fields follow", future: { nested: [1, 2, 3] } }, 50);
    await ctx.draw("d1", { k: "hologram", x: 1 }, 50);
    await ctx.draw("d2", { k: "line", from: [area.x, area.y], to: [area.x + 120, area.y + 20], flourish: true, width: "3" }, 50);
    await ctx.draw("d3", { k: "rect", x: "40", y: "60", w: "100", h: "50" }, 50);
    await ctx.draw("d4", { k: "text", x: area.x, y: area.y + 40, size: 18, text: "héllo 😀 日本 ±√π" }, 50);
    await ctx.draw("d5", { k: "line", from: ["nan", 1], to: [5, 5] }, 50);
    await ctx.draw("d6", { k: "stroke", points: [] }, 50);
    await ctx.raw("x".repeat(ctx.chunked ? 100 : 70000));
    await ctx.draw("d7", { k: "ellipse", x: area.x, y: area.y + 70, w: 90, h: 50, color: "#d62828" }, 50);
    await ctx.say("done", {}, 50);
  },
  undo: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.draw("d1", { k: "rect", x: area.x, y: area.y, w: 120, h: 60 }, 200);
    await ctx.draw("d2", { k: "ellipse", x: area.x + 20, y: area.y + 10, w: 80, h: 40 }, 200);
    await ctx.draw("d3", { k: "undo", ids: ["d1", "gone-long-ago"] }, 300);
    await ctx.draw("d4", { k: "undo", ids: ["never-existed"] }, 100);
    await ctx.draw("d5r1", { k: "text", x: area.x, y: area.y + 80, size: 20, text: "only the ellipse is left" }, 200);
    await ctx.say("done", {}, 100);
  },
  late: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    await ctx.sleep(25000);
    await ctx.burst([
      { type: "draw", fields: { id: "l1", op: { k: "text", x: area.x, y: area.y, size: 20, text: "that took a while" } } },
      { type: "draw", fields: { id: "l2", op: { k: "arrow", from: [area.x + 20, area.y + 30], to: [area.x + 120, area.y + 90] } } },
      { type: "done" },
    ]);
  },
  essay: async (ctx) => {
    await ctx.say("start", {}, 100);
    for (let index = 0; index < 30; index += 1) {
      await ctx.draw(`e${String(index)}`, { k: "text", x: 40, y: 60 + index * 22, size: 16, text: "the quick brown fox jumps over the lazy dog, twice" }, 30);
    }
    await ctx.say("done", {}, 100);
  },
  // Replays an answer a real model gave (a run's events.jsonl): `[replay] <case>` with `--replay-dir <dir of <case>/events.jsonl>`. Its lines are
  // {"k": op, ...}; {"k":"say","text"} is the answer's text line. One line every 300 ms, as a model streams them.
  replay: async (ctx) => {
    const name = /\[replay\]\s*([\w.-]+)/.exec(ctx.data.question)?.[1] ?? "";
    const dir = process.argv[process.argv.indexOf("--replay-dir") + 1] ?? "";
    const events = await Bun.file(`${dir}/${name}/events.jsonl`).text();
    let reply = "";
    for (const row of events.split("\n")) {
      const event: unknown = parseJson(row);
      const inner = isObject(event) ? objectField(event, "event") : undefined;
      if (inner !== undefined && stringField(inner, "kind") === "end") {
        reply = stringField(inner, "text") ?? "";
      }
    }
    await ctx.say("start", {}, 300);
    let index = 0;
    for (const text of reply.split("\n")) {
      const op = parseJson(text);
      if (!isObject(op)) {
        continue;
      }
      index += 1;
      if (op.k === "say") {
        await ctx.say("text", { text: stringField(op, "text") ?? "" }, 300);
      } else {
        await ctx.draw(`r${String(index)}`, op, 300);
      }
    }
    await ctx.say("done", {}, 100);
  },
  long: async (ctx) => {
    const area = freeArea(ctx.data);
    await ctx.say("start", {}, 100);
    for (let index = 0; index < 60; index += 1) {
      await ctx.draw(`l${String(index)}`, { k: "line", from: [area.x, area.y + index * 4], to: [area.x + 380, area.y + index * 4 + 2] }, 20);
    }
    await ctx.say("done", {}, 100);
  },
};

function pickScript(question: string): { name: string; script: Script } {
  const match = /\[(\w+)\]/.exec(question);
  const wanted = match?.[1];
  const name = wanted !== undefined && wanted in scripts ? wanted : "draw";
  return { name, script: scripts[name] ?? scripts.draw ?? fallback };
}

function readSettings(argv: string[]): Settings {
  const read = (flag: string, fallback: number): number => {
    const index = argv.indexOf(flag);
    const text = index >= 0 ? argv[index + 1] : undefined;
    const value = text === undefined ? Number.NaN : Number(text);
    return Number.isFinite(value) && value >= 0 ? value : fallback;
  };
  return {
    port: read("--port", 0),
    lifetimeMs: read("--lifetime-ms", 10 * 60 * 1000),
    pingMs: read("--ping-ms", 10000),
    speed: read("--speed", 1),
    chunkBytes: read("--chunk-bytes", 0),
    maxAsks: read("--max-asks", 100),
    maxStreams: read("--max-streams", 16),
    maxLines: read("--max-lines", 2000),
    maxScriptMs: read("--max-script-ms", 90000),
    queueLimit: read("--queue-limit", 20),
  };
}

function json(status: number, body: Json): Response {
  return new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function startServer(settings: Settings) {
  const asks = new Map<string, Ask>();
  const attempts = new Map<string, number>();
  let streams = 0;

  const notify = (ask: Ask): void => {
    const waiting = ask.wake.splice(0);
    for (const wake of waiting) {
      wake();
    }
  };

  const append = (ask: Ask, text: string): void => {
    if (ask.finished || ask.lines.length >= settings.maxLines) {
      return;
    }
    ask.lines.push(text);
    notify(ask);
  };

  const numbered = (ask: Ask, type: string, fields: JsonObject): string => {
    const numberOfLine = ask.lines.length + 1;
    return JSON.stringify({ n: numberOfLine, t: type, ...fields });
  };

  const makeContext = (ask: Ask): Context => {
    const pause = (ms: number): Promise<void> => sleep(ms * settings.speed);
    const terminal = (type: string): boolean => type === "done" || type === "error";
    const say = async (type: string, fields: JsonObject = {}, delayMs = 0): Promise<void> => {
      await pause(delayMs);
      if (ask.cancelled) {
        return;
      }
      append(ask, numbered(ask, type, fields));
      if (terminal(type)) {
        ask.finished = true;
      }
    };
    return {
      data: ask.data,
      ask,
      chunked: settings.chunkBytes > 0,
      say,
      draw: (id, op, delayMs = 0) => say("draw", { id, op }, delayMs),
      raw: async (text) => {
        append(ask, text);
        await pause(10);
      },
      burst: (lines) => {
        const texts: string[] = [];
        for (const line of lines) {
          texts.push(JSON.stringify({ n: ask.lines.length + texts.length + 1, t: line.type, ...(line.fields ?? {}) }));
        }
        texts.forEach((text, index) => {
          const type = lines[index]?.type ?? "";
          ask.lines.push(text);
          if (terminal(type)) {
            ask.finished = true;
          }
        });
        notify(ask);
        return Promise.resolve();
      },
      drop: async () => {
        const resumesBefore = ask.resumes;
        ask.dropAt = ask.lines.length;
        notify(ask);
        const deadline = Date.now() + 15000;
        while (ask.resumes === resumesBefore && Date.now() < deadline && !ask.cancelled) {
          await sleep(20);
        }
      },
      awaitResult: (id, timeoutMs) =>
        new Promise<JsonObject | null>((resolve) => {
          const timer = setTimeout(() => {
            ask.resultWaiters.delete(id);
            resolve(null);
          }, timeoutMs);
          ask.resultWaiters.set(id, (value) => {
            clearTimeout(timer);
            resolve(value);
          });
        }),
      sleep: pause,
    };
  };

  const run = async (ask: Ask, script: Script): Promise<void> => {
    const guard = sleep(settings.maxScriptMs).then(() => {
      throw new Error("script timed out");
    });
    try {
      await Promise.race([script(makeContext(ask)), guard]);
    } catch (error) {
      if (!ask.finished) {
        ask.lines.push(JSON.stringify({ n: ask.lines.length + 1, t: "error", message: error instanceof Error ? error.message : "script failed" }));
      }
    }
    if (ask.cancelled && !ask.finished) {
      ask.lines.push(JSON.stringify({ n: ask.lines.length + 1, t: "done", cancelled: true }));
    }
    ask.finished = true;
    notify(ask);
  };

  const streamLines = (ask: Ask, after: number): Response => {
    const encoder = new TextEncoder();
    let closed = false;
    streams += 1;
    const isClosed = (): boolean => closed;
    const release = (): void => {
      if (!closed) {
        closed = true;
        streams -= 1;
      }
    };
    const body = new ReadableStream<Uint8Array>({
      async start(controller) {
        let next = Math.max(after, 0);
        const write = async (text: string): Promise<void> => {
          const bytes = encoder.encode(text);
          const size = settings.chunkBytes > 0 ? settings.chunkBytes : bytes.length;
          for (let offset = 0; offset < bytes.length; offset += size) {
            controller.enqueue(bytes.slice(offset, offset + size));
            if (settings.chunkBytes > 0) {
              await sleep(1);
            }
          }
        };
        try {
          while (!isClosed()) {
            while (next < ask.lines.length) {
              const line = ask.lines[next];
              next += 1;
              if (line !== undefined) {
                await write(`${line}\n`);
              }
              if (ask.dropAt !== null && next >= ask.dropAt) {
                ask.dropAt = null;
                await sleep(40);
                controller.error(new Error("dropped on purpose"));
                release();
                return;
              }
            }
            if (ask.finished && next >= ask.lines.length) {
              controller.close();
              release();
              return;
            }
            const woke = await new Promise<boolean>((resolve) => {
              const timer = setTimeout(() => {
                resolve(false);
              }, settings.pingMs);
              ask.wake.push(() => {
                clearTimeout(timer);
                resolve(true);
              });
            });
            if (!woke && !isClosed()) {
              await write('{"t":"ping"}\n');
            }
          }
        } catch {
          release();
        }
      },
      cancel() {
        release();
      },
    });
    return new Response(body, { headers: { "content-type": "application/x-ndjson", "cache-control": "no-store" } });
  };

  const waiting = (): number => [...asks.values()].filter((ask) => !ask.finished).length;

  const handle = async (request: Request): Promise<Response> => {
    const url = new URL(request.url);
    const path = url.pathname;
    if (request.method === "GET" && path === "/v1/health") {
      return json(200, { v: 1, ok: true });
    }
    if (request.method === "POST" && path === "/v1/ask") {
      if (!(request.headers.get("content-type") ?? "").startsWith("application/json")) {
        return json(400, { error: "content-type must be application/json" });
      }
      const declared = Number(request.headers.get("content-length") ?? "0");
      if (declared > BODY_LIMIT) {
        return json(413, { error: "request too large" });
      }
      const text = await request.text();
      if (text.length > BODY_LIMIT) {
        return json(413, { error: "request too large" });
      }
      const body = parseJson(text);
      const parsed = body === undefined ? "not JSON" : parseAsk(body);
      if (typeof parsed === "string") {
        return json(400, { error: parsed });
      }
      const dump = process.argv.indexOf("--dump-dir");
      if (dump >= 0 && isObject(body)) {
        const selection = objectField(body, "selection");
        const png = selection === undefined ? undefined : stringField(selection, "png");
        if (png !== undefined) {
          await Bun.write(`${process.argv[dump + 1] ?? "."}/${parsed.id}.png`, Buffer.from(png, "base64"));
        }
      }
      const existing = asks.get(parsed.id);
      if (existing !== undefined) {
        existing.posts += 1;
        return streamLines(existing, 0);
      }
      const reject = /\[reject(\d{3})\]/.exec(parsed.question)?.[1];
      if (reject !== undefined) {
        return json(Number(reject), { error: `rejected on purpose (${reject})` });
      }
      if (parsed.question.includes("[unavailable]")) {
        const tries = (attempts.get(parsed.id) ?? 0) + 1;
        attempts.set(parsed.id, tries);
        if (tries <= 2) {
          return json(503, { error: "20 questions are waiting, try again in a moment" });
        }
      }
      if (parsed.question.includes("[notsetup]")) {
        return json(503, { error: "the plugin is not set up yet: choose a chat for it in orca" });
      }
      if (waiting() >= settings.queueLimit || asks.size >= settings.maxAsks) {
        return json(503, { error: "too many questions are waiting" });
      }
      if (streams >= settings.maxStreams) {
        return json(503, { error: "too many open streams" });
      }
      const ask: Ask = {
        data: parsed,
        lines: [],
        finished: false,
        cancelled: false,
        dropAt: null,
        resumes: 0,
        results: [],
        outcome: null,
        cancelCalls: 0,
        forgetOnResume: false,
        wake: [],
        resultWaiters: new Map(),
        posts: 1,
        startedAt: Date.now(),
      };
      asks.set(parsed.id, ask);
      const { script } = pickScript(parsed.question);
      if (!parsed.pictureOk) {
        ask.lines.push(JSON.stringify({ n: 1, t: "error", message: "the selection picture is not a PNG of at most 2000 px and 5 MB" }));
        ask.finished = true;
      } else {
        void run(ask, script);
      }
      return streamLines(ask, 0);
    }
    const match = /^\/v1\/ask\/([^/]+)(?:\/(result|outcome|cancel))?$/.exec(path);
    const id = match?.[1];
    const action = match?.[2];
    const debug = /^\/_debug\/([^/]+)$/.exec(path)?.[1];
    if (debug === "latest") {
      const ids = [...asks.keys()];
      return json(200, { id: ids[ids.length - 1] ?? null });
    }
    if (debug !== undefined) {
      const ask = asks.get(debug);
      return ask === undefined
        ? json(404, { error: "unknown" })
        : json(200, { results: ask.results, outcome: ask.outcome, cancelCalls: ask.cancelCalls, lines: ask.lines.length, resumes: ask.resumes, posts: ask.posts });
    }
    if (id === undefined) {
      return json(404, { error: "not found" });
    }
    const ask = asks.get(decodeURIComponent(id));
    if (ask === undefined) {
      return json(404, { error: "unknown ask" });
    }
    if (request.method === "GET" && action === undefined) {
      ask.resumes += 1;
      if (ask.forgetOnResume) {
        asks.delete(ask.data.id);
        return json(404, { error: "the answer was lost" });
      }
      const after = Number(url.searchParams.get("after") ?? "0");
      return streamLines(ask, Number.isFinite(after) ? after : 0);
    }
    if (request.method === "POST" && action !== undefined) {
      const declared = Number(request.headers.get("content-length") ?? "0");
      if (declared > BODY_LIMIT) {
        return json(413, { error: "request too large" });
      }
      if (action === "cancel") {
        ask.cancelCalls += 1;
        ask.cancelled = true;
        if (!ask.finished) {
          ask.lines.push(JSON.stringify({ n: ask.lines.length + 1, t: "done", cancelled: true }));
          ask.finished = true;
          notify(ask);
        }
        return new Response(null, { status: 202 });
      }
      const body = parseJson(await request.text());
      if (body === undefined || !isObject(body)) {
        return json(400, { error: "body must be a JSON object" });
      }
      if (action === "outcome") {
        ask.outcome = body.kept === true;
        return new Response(null, { status: 204 });
      }
      ask.results.push(body);
      const needId = stringField(body, "id");
      const waiter = needId === undefined ? undefined : ask.resultWaiters.get(needId);
      if (needId !== undefined && waiter !== undefined) {
        ask.resultWaiters.delete(needId);
        waiter(body);
      }
      return new Response(null, { status: 204 });
    }
    return json(404, { error: "not found" });
  };

  const server = Bun.serve({
    hostname: "127.0.0.1",
    port: settings.port,
    idleTimeout: 60,
    maxRequestBodySize: BODY_LIMIT + 1024,
    fetch: handle,
  });
  return server;
}

const settings = readSettings(Bun.argv.slice(2));
const server = startServer(settings);
console.log(JSON.stringify({ url: `http://127.0.0.1:${String(server.port)}`, lifetimeMs: settings.lifetimeMs }));
setTimeout(() => {
  void server.stop(true);
  process.exit(0);
}, settings.lifetimeMs);
