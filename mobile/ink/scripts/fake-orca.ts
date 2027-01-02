type Json = string | number | boolean | null | Json[] | { [key: string]: Json };
type JsonObject = Record<string, Json>;
type Rect = { x: number; y: number; w: number; h: number };

type Settings = {
  port: number;
  lifetimeMs: number;
  heartbeatMs: number;
  speed: number;
  replayDir: string;
  dumpDir: string;
  maxParallel: number;
};

type Seen = {
  id: string;
  conversation: string;
  messages: number;
  question: string;
  pngBytes: number;
  pngWidth: number;
  pngHeight: number;
  paper: string;
  pageNumber: number;
  pageCount: number;
  pageWidth: number;
  pageHeight: number;
  pageId: string;
  notebookId: string;
  selection: Rect;
  cardWidth: number;
  cardUsedHeight: number;
  closed: boolean;
  finished: boolean;
};

type Context = {
  seen: Seen;
  area: Rect;
  text: (text: string, delayMs?: number) => Promise<void>;
  op: (op: JsonObject, delayMs?: number) => Promise<void>;
  comment: (delayMs?: number) => Promise<void>;
  raw: (bytes: string, delayMs?: number) => Promise<void>;
  drop: () => Promise<void>;
  fail: (message: string, delayMs?: number) => Promise<void>;
  wait: (ms: number) => Promise<void>;
};

type Script = (ctx: Context) => Promise<void>;
type Parsed = { ok: true; seen: Seen; question: string; png: Uint8Array } | { ok: false; status: number; message: string };

const BODY_LIMIT = 12 * 1024 * 1024;
const BASE64_LIMIT = 5_000_000;
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

function isObject(value: unknown): value is JsonObject {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function parseJson(text: string): unknown {
  try {
    return JSON.parse(text);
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

function rectFrom(value: unknown): Rect | undefined {
  if (!isObject(value)) {
    return undefined;
  }
  const x = numberField(value, "x");
  const y = numberField(value, "y");
  const w = numberField(value, "w");
  const h = numberField(value, "h");
  return x === undefined || y === undefined || w === undefined || h === undefined ? undefined : { x, y, w, h };
}

function pngSize(bytes: Uint8Array): { width: number; height: number } | undefined {
  if (bytes.length < 24 || !PNG_SIGNATURE.every((byte, index) => bytes[index] === byte)) {
    return undefined;
  }
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  return { width: view.getUint32(16), height: view.getUint32(20) };
}

function errorResponse(status: number, message: string): Response {
  const type = status >= 500 ? "server_error" : "invalid_request_error";
  return new Response(JSON.stringify({ error: { message, type, code: String(status) } }), { status, headers: { "content-type": "application/json" } });
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function lastUserParts(messages: unknown[]): JsonObject[] {
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index];
    if (isObject(message) && message.role === "user") {
      const content = message.content;
      return Array.isArray(content) ? content.filter(isObject) : [];
    }
  }
  return [];
}

function parseRequest(body: unknown): Parsed {
  const bad = (message: string): Parsed => ({ ok: false, status: 400, message });
  if (!isObject(body) || body.stream !== true || typeof body.model !== "string") {
    return bad("model and stream: true are required");
  }
  const messages = body.messages;
  const raven = objectField(body, "raven");
  if (!Array.isArray(messages) || messages.length === 0 || raven === undefined) {
    return bad("messages and raven are required");
  }
  const parts = lastUserParts(messages);
  const textPart = parts.find((part) => part.type === "text");
  const imagePart = parts.find((part) => part.type === "image_url");
  const question = textPart === undefined ? undefined : stringField(textPart, "text");
  const image = imagePart === undefined ? undefined : objectField(imagePart, "image_url");
  const url = image === undefined ? undefined : stringField(image, "url");
  const prefix = "data:image/png;base64,";
  if (question === undefined || !(url?.startsWith(prefix) ?? false) || url === undefined) {
    return bad("the newest user message needs a text part and a PNG image_url part");
  }
  const encoded = url.slice(prefix.length);
  if (encoded.length > BASE64_LIMIT) {
    return { ok: false, status: 413, message: "the picture is over 5,000,000 characters of base64" };
  }
  const png = Buffer.from(encoded, "base64");
  const size = pngSize(png);
  if (size === undefined || Math.max(size.width, size.height) > 2000) {
    return bad("the picture is not a PNG of at most 2000 px");
  }
  const notebook = objectField(raven, "notebook");
  const page = objectField(raven, "page");
  const conversation = stringField(raven, "conversation");
  const selection = rectFrom(raven.selection);
  const pageNumber = page === undefined ? undefined : numberField(page, "number");
  const pageCount = page === undefined ? undefined : numberField(page, "count");
  const pageWidth = page === undefined ? undefined : numberField(page, "width");
  const pageHeight = page === undefined ? undefined : numberField(page, "height");
  const pageId = page === undefined ? undefined : stringField(page, "id");
  const paper = page === undefined ? undefined : stringField(page, "paper");
  const notebookId = notebook === undefined ? undefined : stringField(notebook, "id");
  if (conversation === undefined || selection === undefined || pageNumber === undefined || pageCount === undefined || pageWidth === undefined || pageHeight === undefined || pageId === undefined || notebookId === undefined) {
    return bad("raven needs conversation, notebook.id, page {id, number, count, width, height, paper} and selection");
  }
  if (paper !== "dark" && paper !== "light") {
    return bad("page.paper must be dark or light");
  }
  const card = objectField(raven, "card");
  const cardWidth = card === undefined ? undefined : numberField(card, "width");
  const cardUsedHeight = card === undefined ? undefined : numberField(card, "usedHeight");
  if (cardWidth === undefined || cardUsedHeight === undefined || cardWidth < 100 || cardUsedHeight < 0) {
    return bad("raven.card needs width and usedHeight");
  }
  return {
    ok: true,
    question,
    png,
    seen: {
      id: crypto.randomUUID(),
      conversation,
      messages: messages.length,
      question,
      pngBytes: encoded.length,
      pngWidth: size.width,
      pngHeight: size.height,
      paper,
      pageNumber,
      pageCount,
      pageWidth,
      pageHeight,
      pageId,
      notebookId,
      selection,
      cardWidth,
      cardUsedHeight,
      closed: false,
      finished: false,
    },
  };
}

function chop(text: string, random: () => number): string[] {
  const letters = Array.from(text);
  const pieces: string[] = [];
  let index = 0;
  while (index < letters.length) {
    const take = 1 + Math.floor(random() * 12);
    pieces.push(letters.slice(index, index + take).join(""));
    index += take;
  }
  return pieces;
}

const scripts: Record<string, Script> = {
  draw: async (ctx) => {
    const area = ctx.area;
    await ctx.op({ k: "text", id: "d1", x: area.x, y: area.y, size: 22, text: "F = ma", color: "1F6FEB" }, 400);
    await ctx.op({ k: "arrow", id: "d2", from: [area.x + 90, area.y + 40], to: [area.x + 170, area.y + 64] }, 400);
    await ctx.op({ k: "rect", id: "d3", x: area.x - 8, y: area.y - 6, w: 110, h: 40 }, 400);
    await ctx.op({ k: "graph", id: "d4", x: area.x, y: area.y + 70, w: 220, h: 130, xRange: [-6.3, 6.3], yRange: [-2, 2], fns: ["sin(x)", "cos(x)/2"], axes: true }, 500);
    await ctx.op({ k: "highlight", id: "d5", x: area.x, y: area.y - 6, w: 110, h: 34 }, 400);
    await ctx.op({ k: "say", text: "that is newton's second law" }, 200);
  },
  slow: async (ctx) => {
    const area = ctx.area;
    for (let index = 0; index < 5; index += 1) {
      await ctx.op({ k: "text", x: area.x, y: area.y + index * 26, size: 20, text: `line ${String(index + 1)} of a slow answer, written one at a time` }, 1500);
    }
    await ctx.op({ k: "say", text: "that was slow" }, 200);
  },
  burst: async (ctx) => {
    const area = ctx.area;
    await ctx.text(
      [
        JSON.stringify({ k: "text", x: area.x, y: area.y, size: 20, text: "all of this arrives at once" }),
        JSON.stringify({ k: "line", from: [area.x, area.y + 30], to: [area.x + 240, area.y + 30] }),
        JSON.stringify({ k: "ellipse", x: area.x, y: area.y + 50, w: 120, h: 70 }),
        JSON.stringify({ k: "curve", points: [[area.x + 140, area.y + 120], [area.x + 190, area.y + 60], [area.x + 240, area.y + 120]] }),
        JSON.stringify({ k: "graph", x: area.x, y: area.y + 140, w: 200, h: 100, xRange: [-3, 3], yRange: [-1, 5], fns: ["x^2"], axes: true }),
      ].join("\n") + "\n",
      300,
    );
  },
  drop: async (ctx) => {
    const area = ctx.area;
    await ctx.op({ k: "text", x: area.x, y: area.y, size: 20, text: "before the drop" }, 150);
    await ctx.op({ k: "line", from: [area.x, area.y + 30], to: [area.x + 200, area.y + 30] }, 150);
    await ctx.drop();
  },
  error: async (ctx) => {
    const area = ctx.area;
    await ctx.op({ k: "line", from: [area.x, area.y], to: [area.x + 100, area.y + 40] }, 150);
    await ctx.fail("the agent ran out of budget", 150);
  },
  late: async (ctx) => {
    const area = ctx.area;
    for (let second = 0; second < 25; second += 1) {
      await ctx.comment(1000);
    }
    await ctx.text(
      [JSON.stringify({ k: "text", x: area.x, y: area.y, size: 20, text: "that took a while" }), JSON.stringify({ k: "arrow", from: [area.x + 20, area.y + 30], to: [area.x + 120, area.y + 90] })].join("\n") + "\n",
    );
  },
  undo: async (ctx) => {
    const area = ctx.area;
    await ctx.op({ k: "rect", id: "a", x: area.x, y: area.y, w: 120, h: 60 }, 200);
    await ctx.op({ k: "ellipse", id: "b", x: area.x + 20, y: area.y + 10, w: 80, h: 40 }, 200);
    await ctx.op({ k: "undo", ids: ["a", "gone-long-ago"] }, 300);
    await ctx.op({ k: "text", x: area.x, y: area.y + 80, size: 20, text: "only the ellipse is left" }, 200);
  },
  garbage: async (ctx) => {
    const area = ctx.area;
    await ctx.raw("this line is not json, so it is the text line\n", 50);
    await ctx.raw('{"k":"hologram","x":1}\n{"k":"line","from":["nan",1],"to":[5,5]}\n{"k":"stroke","points":[]}\n{"k":"line","from":[1,1\n', 50);
    await ctx.op({ k: "line", id: "g1", from: [area.x, area.y], to: [area.x + 120, area.y + 20], flourish: true, width: "3" }, 50);
    await ctx.op({ k: "rect", id: "g1", x: area.x, y: area.y + 40, w: 90, h: 50 }, 50);
    await ctx.op({ k: "text", x: area.x, y: area.y + 100, size: 18, text: "héllo 😀 日本 ±√π" }, 50);
    await ctx.op({ k: "ellipse", x: area.x, y: area.y + 130, w: 90, h: 50, color: "#d62828" }, 50);
  },
  long: async (ctx) => {
    const area = ctx.area;
    for (let index = 0; index < 60; index += 1) {
      await ctx.op({ k: "line", from: [area.x, area.y + index * 4], to: [area.x + 300, area.y + index * 4 + 2] }, 20);
    }
  },
  essay: async (ctx) => {
    for (let index = 0; index < 30; index += 1) {
      await ctx.op({ k: "text", x: 16, y: 16 + index * 42, size: 16, maxWidth: 320, text: "the quick brown fox jumps over the lazy dog, twice" }, 30);
    }
  },
  replay: async (ctx) => {
    const name = /\[replay\]\s*([\w.-]+)/.exec(ctx.seen.question)?.[1] ?? "";
    const reply = await Bun.file(`${settingsFrom(Bun.argv.slice(2)).replayDir}/${name}.jsonl`).text();
    const think = Number(/\[think(\d+)\]/.exec(ctx.seen.question)?.[1] ?? "0");
    await ctx.wait(think);
    await ctx.text(reply.endsWith("\n") ? reply : `${reply}\n`);
  },
};

function settingsFrom(argv: string[]): Settings {
  const number = (flag: string, fallback: number): number => {
    const text = argv[argv.indexOf(flag) + 1];
    const value = text === undefined ? Number.NaN : Number(text);
    return argv.includes(flag) && Number.isFinite(value) && value >= 0 ? value : fallback;
  };
  const word = (flag: string): string => (argv.includes(flag) ? (argv[argv.indexOf(flag) + 1] ?? "") : "");
  return {
    port: number("--port", 0),
    lifetimeMs: number("--lifetime-ms", 10 * 60 * 1000),
    heartbeatMs: number("--heartbeat-ms", 2000),
    speed: number("--speed", 1),
    replayDir: word("--replay-dir").length > 0 ? word("--replay-dir") : `${import.meta.dir}/replays`,
    dumpDir: word("--dump-dir"),
    maxParallel: number("--max-parallel", 3),
  };
}

function pick(question: string): { name: string; script: Script } {
  const wanted = /\[(\w+)\]/.exec(question)?.[1];
  const name = wanted !== undefined && wanted in scripts ? wanted : "draw";
  return { name, script: scripts[name] ?? scripts.draw ?? (() => Promise.resolve()) };
}

function startServer(settings: Settings) {
  const encoder = new TextEncoder();
  const answering = new Set<string>();
  const history: Seen[] = [];
  let random = 1;
  const next = (): number => {
    random = (random * 1103515245 + 12345) % 2147483648;
    return random / 2147483648;
  };

  const answer = (seen: Seen, question: string): Response => {
    const chosen = pick(question);
    let controllerRef: ReadableStreamDefaultController<Uint8Array> | undefined;
    const isClosed = (): boolean => seen.closed;
    let failed = false;
    let queue: Promise<void> = Promise.resolve();
    const put = (bytes: string): Promise<void> => {
      queue = queue.then(async () => {
        const controller = controllerRef;
        if (seen.closed || controller === undefined) {
          return;
        }
        const data = encoder.encode(bytes);
        let offset = 0;
        while (offset < data.length && !seen.closed) {
          const take = Math.min(1 + Math.floor(next() * 40), data.length - offset);
          try {
            controller.enqueue(data.slice(offset, offset + take));
          } catch {
            seen.closed = true;
          }
          offset += take;
          await sleep(0);
        }
      });
      return queue;
    };
    const write = async (bytes: string, delayMs = 0): Promise<void> => {
      await sleep(delayMs * settings.speed);
      await put(bytes);
    };
    const chunk = (delta: JsonObject, finish: string | null, extra: JsonObject = {}): string =>
      `data: ${JSON.stringify({ id: `chatcmpl-${seen.id}`, object: "chat.completion.chunk", created: 1, model: "raven", ...extra, choices: [{ index: 0, delta, finish_reason: finish }] })}\n\n`;
    const text = async (content: string, delayMs = 0): Promise<void> => {
      await sleep(delayMs * settings.speed);
      for (const piece of chop(content, next)) {
        await write(chunk({ content: piece }, null));
      }
    };
    const context: Context = {
      seen,
      area: { x: 16, y: seen.cardUsedHeight > 0 ? seen.cardUsedHeight + 16 : 16, w: seen.cardWidth - 32, h: 200 },
      text,
      op: (op, delayMs = 0) => text(`${JSON.stringify(op)}\n`, delayMs),
      comment: (delayMs = 0) => write(": keep-alive\n\n", delayMs),
      raw: (bytes, delayMs = 0) => text(bytes, delayMs),
      drop: async () => {
        await sleep(40);
        controllerRef?.error(new Error("dropped on purpose"));
        seen.closed = true;
      },
      fail: async (message, delayMs = 0) => {
        await write(`data: ${JSON.stringify({ error: { message, type: "server_error" } })}\n\n`, delayMs);
        failed = true;
      },
      wait: (ms) => sleep(ms * settings.speed),
    };
    const body = new ReadableStream<Uint8Array>({
      start: (controller) => {
        controllerRef = controller;
        const beat = setInterval(() => {
          if (!seen.closed && !seen.finished) {
            void put(": keep-alive\n\n");
          }
        }, settings.heartbeatMs);
        const run = async (): Promise<void> => {
          await write(": keep-alive\n\n");
          await write(chunk({ role: "assistant", content: "" }, null, { raven: { bubble: { name: "sage", desc: "explains with a drawing" } } }));
          try {
            await chosen.script(context);
          } finally {
            clearInterval(beat);
          }
          if (!seen.closed) {
            if (!failed) {
              await write(chunk({}, "stop"));
              await write("data: [DONE]\n\n");
            }
            seen.finished = true;
            if (!isClosed()) {
              controller.close();
            }
          }
          answering.delete(seen.conversation);
        };
        void run().catch(() => {
          seen.closed = true;
          answering.delete(seen.conversation);
        });
      },
      cancel: () => {
        seen.closed = true;
        answering.delete(seen.conversation);
      },
    });
    return new Response(body, { headers: { "content-type": "text/event-stream", "cache-control": "no-store" } });
  };

  const handle = async (request: Request): Promise<Response> => {
    const url = new URL(request.url);
    if (request.method === "GET" && url.pathname === "/_debug/latest") {
      return Response.json(history[history.length - 1] ?? null);
    }
    if (request.method !== "POST" || url.pathname !== "/v1/chat/completions") {
      return errorResponse(404, "not found");
    }
    if (!(request.headers.get("content-type") ?? "").startsWith("application/json")) {
      return errorResponse(400, "content-type must be application/json");
    }
    if (Number(request.headers.get("content-length") ?? "0") > BODY_LIMIT) {
      return errorResponse(413, "request too large");
    }
    const parsed = parseRequest(parseJson(await request.text()));
    if (!parsed.ok) {
      return errorResponse(parsed.status, parsed.message);
    }
    const { seen, question, png } = parsed;
    history.push(seen);
    const reject = /\[reject(\d{3})\]/.exec(question)?.[1];
    if (reject !== undefined) {
      return errorResponse(Number(reject), `rejected on purpose (${reject})`);
    }
    if (question.includes("[redirect]") && url.search !== "?moved") {
      return new Response(null, { status: 307, headers: { location: "/v1/chat/completions?moved" } });
    }
    if (answering.has(seen.conversation)) {
      return errorResponse(409, "this conversation is already answering");
    }
    if (answering.size >= settings.maxParallel) {
      return errorResponse(503, `${String(settings.maxParallel)} questions are already being answered, try again in a moment`);
    }
    if (settings.dumpDir.length > 0) {
      await Bun.write(`${settings.dumpDir}/${seen.id}.png`, png);
    }
    answering.add(seen.conversation);
    return answer(seen, question);
  };

  return Bun.serve({ hostname: "127.0.0.1", port: settings.port, idleTimeout: 0, maxRequestBodySize: BODY_LIMIT + 1024, fetch: handle });
}

const settings = settingsFrom(Bun.argv.slice(2));
const server = startServer(settings);
console.log(JSON.stringify({ url: `http://127.0.0.1:${String(server.port)}`, lifetimeMs: settings.lifetimeMs }));
setTimeout(() => {
  void server.stop(true);
  process.exit(0);
}, settings.lifetimeMs);
