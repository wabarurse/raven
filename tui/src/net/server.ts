export const PROD_API_URL = "https://twozero-api.wq0x2e82a.com";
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
  return h !== null && h === hostOf(PROD_API_URL);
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
    return choice;
  }
  return isDev ? LOCAL_API_URL : PROD_API_URL;
}
