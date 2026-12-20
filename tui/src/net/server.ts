export const PROD_API_URL = "https://0x2e82a.tailc92ff8.ts.net:8443";
export const PUBLIC_URL = "https://twozero-api.wq0x2e82a.com";
export const LEGACY_API_URL = PUBLIC_URL;
export const LOCAL_API_URL = "http://localhost:8080";

function parse(url: string): URL | null {
  try {
    return new URL(url);
  } catch {
    return null;
  }
}

function isLoopback(url: URL): boolean {
  return (url.protocol === "http:" || url.protocol === "https:") && (url.hostname === "localhost" || url.hostname === "127.0.0.1" || url.hostname === "[::1]");
}

export function isLoopbackUrl(url: string): boolean {
  const u = parse(url);
  return u !== null && isLoopback(u);
}

function hostOf(url: string): string | null {
  const u = parse(url.trim());
  if (u === null || u.hostname === "") {
    return null;
  }
  return u.hostname.replace(/\.+$/, "").toLowerCase();
}

export function isProductionUrl(url: string): boolean {
  const h = hostOf(url);
  return h !== null && (h === hostOf(PROD_API_URL) || h === hostOf(PUBLIC_URL));
}

function isLegacyUrl(url: string): boolean {
  const h = hostOf(url);
  return h !== null && h === hostOf(LEGACY_API_URL);
}

export function sameServer(a: string, b: string): boolean {
  const norm = (url: string): string => (isLegacyUrl(url) ? PROD_API_URL : url);
  return norm(a) === norm(b);
}

export function shareBase(server: string): string {
  return isProductionUrl(server) ? PUBLIC_URL : server;
}

export function loopbackOrigin(requested: string): string {
  const u = parse(requested);
  return u !== null && isLoopback(u) ? u.origin : LOCAL_API_URL;
}

function given(v: string | null): string | null {
  if (v === null) {
    return null;
  }
  const t = v.trim();
  return t === "" ? null : t;
}

export function resolveApiUrl(testApiUrl: string | null, saved: string | null, envApiUrl: string | null, isDev: boolean): string {
  const pinned = given(testApiUrl);
  if (pinned !== null) {
    return loopbackOrigin(pinned);
  }
  const choice = given(envApiUrl) ?? given(saved);
  if (choice !== null && !(isDev && isProductionUrl(choice))) {
    return isLegacyUrl(choice) ? PROD_API_URL : choice;
  }
  return isDev ? LOCAL_API_URL : PROD_API_URL;
}
