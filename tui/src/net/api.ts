import { z } from "zod";
import { err, ok, type Result } from "../result";
import { Secret } from "../store/settings";
import { HttpClient, netErrorText, type HttpFailure, type NetError } from "./guard";

export const REQUEST_TIMEOUT_MS = 20_000;
export const BLOB_TIMEOUT_MS = 300_000;

export type ApiError =
  | { t: "tokenRejected"; url: string }
  | { t: "network"; url: string; message: string }
  | { t: "api"; status: number; code: string; message: string }
  | { t: "status"; status: number; url: string; body: string }
  | { t: "decode"; url: string; message: string }
  | { t: "guard"; error: NetError };

export function apiErrorText(e: ApiError): string {
  switch (e.t) {
    case "tokenRejected":
      return `the server rejected the api token (401) for ${e.url}`;
    case "network":
      return `network error for ${e.url}: ${e.message}`;
    case "api":
      return e.message;
    case "status":
      return `${String(e.status)} for ${e.url}: ${e.body}`;
    case "decode":
      return `the server's answer for ${e.url} was not understood: ${e.message}`;
    case "guard":
      return netErrorText(e.error);
  }
}

export function isTokenRejected(e: ApiError): boolean {
  if (e.t === "tokenRejected") {
    return true;
  }
  if (e.t === "api") {
    return e.status === 401 || e.code === "UNAUTHORIZED";
  }
  return e.t === "status" && e.status === 401;
}

export function encodeUriComponent(text: string): string {
  let out = "";
  for (const byte of new TextEncoder().encode(text)) {
    const c = String.fromCharCode(byte);
    if (/^[A-Za-z0-9\-_.!~*'()]$/.test(c)) {
      out += c;
    } else {
      out += `%${byte.toString(16).toUpperCase().padStart(2, "0")}`;
    }
  }
  return out;
}

function failure(url: string, f: HttpFailure): ApiError {
  return f.t === "guard" ? { t: "guard", error: f.error } : { t: "network", url, message: f.message };
}

const Described = z.object({ code: z.string(), message: z.string() });

export class ApiClient {
  readonly http: HttpClient;
  private baseUrl: string;
  private token: Secret;

  constructor(http: HttpClient, base: string, token: Secret) {
    this.http = http;
    this.baseUrl = base.replace(/\/+$/, "");
    this.token = token;
  }

  base(): string {
    return this.baseUrl;
  }

  setBase(base: string): void {
    this.baseUrl = base.replace(/\/+$/, "");
  }

  setToken(token: Secret): void {
    this.token = token;
  }

  hasToken(): boolean {
    return !this.token.isEmpty();
  }

  authFor(url: string): string | null {
    const base = this.baseUrl;
    if (base === "") {
      return null;
    }
    const rest = url.startsWith(base) ? url.slice(base.length) : null;
    const ours = url === base || (rest !== null && (rest.startsWith("/") || rest.startsWith("?")));
    return ours && !this.token.isEmpty() ? `Bearer ${this.token.expose()}` : null;
  }

  async fetchJson<T>(method: string, path: string, body: string | null, schema: z.ZodType<T>, accept: string | null = null): Promise<Result<T, ApiError>> {
    const url = `${this.baseUrl}${path}`;
    const headers: Record<string, string> = { "content-type": "application/json" };
    if (accept !== null) {
      headers.accept = accept;
    }
    const auth = this.authFor(url);
    if (auth !== null) {
      headers.authorization = auth;
    }
    const res = await this.http.request(url, { method, headers, body: body ?? undefined, timeoutMs: REQUEST_TIMEOUT_MS });
    if (!res.ok) {
      return err(failure(url, res.error));
    }
    const response = res.data;
    if (!response.ok) {
      if (response.status === 401) {
        return err({ t: "tokenRejected", url });
      }
      const text = await response.text().catch(() => "");
      let described: unknown = null;
      try {
        described = JSON.parse(text);
      } catch {
        described = null;
      }
      const d = Described.safeParse(described);
      if (d.success) {
        return err({ t: "api", status: response.status, code: d.data.code, message: d.data.message });
      }
      return err({ t: "status", status: response.status, url, body: Array.from(text).slice(0, 300).join("") });
    }
    let text: string;
    try {
      text = await response.text();
    } catch (e) {
      return err({ t: "network", url, message: e instanceof Error ? e.message : String(e) });
    }
    let raw: unknown;
    try {
      raw = JSON.parse(text);
    } catch (e) {
      return err({ t: "decode", url, message: e instanceof Error ? e.message : String(e) });
    }
    const parsed = z.object({ data: schema }).safeParse(raw);
    if (!parsed.success) {
      return err({ t: "decode", url, message: parsed.error.issues.map((i) => `${i.path.join(".")}: ${i.message}`).join("; ") });
    }
    return ok(parsed.data.data);
  }

  async upload(url: string, bytes: Uint8Array, contentType: string): Promise<Result<null, ApiError>> {
    const headers: Record<string, string> = { "content-type": contentType };
    const auth = this.authFor(url);
    if (auth !== null) {
      headers.authorization = auth;
    }
    const res = await this.http.request(url, { method: "PUT", headers, body: bytes, timeoutMs: BLOB_TIMEOUT_MS });
    if (!res.ok) {
      return err(failure(url, res.error));
    }
    return ApiClient.blobStatus(url, res.data.status);
  }

  async download(url: string): Promise<Result<Uint8Array, ApiError>> {
    const headers: Record<string, string> = {};
    const auth = this.authFor(url);
    if (auth !== null) {
      headers.authorization = auth;
    }
    const res = await this.http.request(url, { method: "GET", headers, timeoutMs: BLOB_TIMEOUT_MS });
    if (!res.ok) {
      return err(failure(url, res.error));
    }
    const s = ApiClient.blobStatus(url, res.data.status);
    if (!s.ok) {
      return s;
    }
    try {
      return ok(new Uint8Array(await res.data.arrayBuffer()));
    } catch (e) {
      return err({ t: "network", url, message: e instanceof Error ? e.message : String(e) });
    }
  }

  private static blobStatus(url: string, status: number): Result<null, ApiError> {
    if (status >= 200 && status < 300) {
      return ok(null);
    }
    if (status === 401) {
      return err({ t: "tokenRejected", url });
    }
    return err({ t: "status", status, url, body: "" });
  }
}
