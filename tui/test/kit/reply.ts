import type { Json } from "./json";
import type { Reply } from "./fakeApi";

export function replyJson(status: number, body: Json): Reply {
  return { status, contentType: "application/json", body: new TextEncoder().encode(JSON.stringify(body)) };
}

export function replyData(data: Json): Reply {
  return replyJson(200, { data });
}

export function replyError(status: number, code: string, message: string): Reply {
  return replyJson(status, { code, message });
}

export function replyBytes(contentType: string, body: Uint8Array): Reply {
  return { status: 200, contentType, body };
}

export function replyNotFound(): Reply {
  return { status: 404, contentType: "text/plain", body: new TextEncoder().encode("404 page not found\n") };
}

export function nowIso(): string {
  return new Date().toISOString();
}

function percentDecode(text: string): string {
  const out: number[] = [];
  const bytes = new TextEncoder().encode(text);
  let at = 0;
  while (at < bytes.length) {
    const b = bytes[at];
    if (b === undefined) {
      break;
    }
    const pair = text.slice(at + 1, at + 3);
    if (b === 37 && /^[0-9a-fA-F]{2}$/.test(pair)) {
      out.push(parseInt(pair, 16));
      at += 3;
    } else {
      out.push(b);
      at += 1;
    }
  }
  return new TextDecoder().decode(new Uint8Array(out));
}

export function queryValue(url: string, key: string): string | null {
  const q = url.indexOf("?");
  if (q < 0) {
    return null;
  }
  for (const pair of url.slice(q + 1).split("&")) {
    const eq = pair.indexOf("=");
    const name = eq < 0 ? pair : pair.slice(0, eq);
    const value = eq < 0 ? "" : pair.slice(eq + 1);
    if (name === key) {
      return percentDecode(value);
    }
  }
  return null;
}

export function parseIso(text: string): number {
  const d = (from: number, to: number): number | null => {
    const part = text.slice(from, to);
    return /^\d+$/.test(part) ? parseInt(part, 10) : null;
  };
  const year = d(0, 4);
  const month = d(5, 7);
  const day = d(8, 10);
  const hour = d(11, 13);
  const minute = d(14, 16);
  const second = d(17, 19);
  if (year === null || month === null || day === null || hour === null || minute === null || second === null) {
    return 0;
  }
  const rest = text.slice(19);
  let fraction = 0;
  if (rest.startsWith(".")) {
    const m = /^\d*/.exec(rest.slice(1));
    const digits = (m === null ? "" : m[0]) + "000";
    fraction = parseInt(digits.slice(0, 3), 10);
  }
  return Date.UTC(year, month - 1, day, hour, minute, second) + fraction;
}
