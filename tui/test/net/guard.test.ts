import { expect, test } from "bun:test";
import { ApiClient, encodeUriComponent, isTokenRejected } from "../../src/net/api";
import { allows, forDev, HttpClient, policyFromEnv } from "../../src/net/guard";
import { isLoopbackUrl, isProductionUrl, LOCAL_API_URL, loopbackOrigin, PROD_API_URL, PUBLIC_URL, resolveApiUrl, sameServer, shareBase } from "../../src/net/server";
import { Secret, serverOrigin } from "../../src/store/settings";

function client(base: string, token: string): ApiClient {
  return new ApiClient(new HttpClient("loopbackOnly"), base, new Secret(token));
}

test("the token is attached only on our own origin", () => {
  const api = client("http://127.0.0.1:8080/", "s3cret");
  expect(api.base()).toBe("http://127.0.0.1:8080");
  for (const ours of ["http://127.0.0.1:8080", "http://127.0.0.1:8080/api/sync/pull?cursor=0", "http://127.0.0.1:8080?x=1", "http://127.0.0.1:8080/api/files/a/content"]) {
    expect(api.authFor(ours)).toBe("Bearer s3cret");
  }
  for (const foreign of [
    "http://127.0.0.1:9000/twozero2/files/a/original.png?X-Amz-Signature=abc",
    "http://127.0.0.1:80801/api",
    "http://127.0.0.1:8080.example.com/api",
    "https://127.0.0.1:8080/api",
    "http://localhost:8080/api",
  ]) {
    expect(api.authFor(foreign)).toBeNull();
  }
  expect(client("http://127.0.0.1:8080", "").authFor("http://127.0.0.1:8080/api")).toBeNull();
  expect(client("", "s3cret").authFor("http://127.0.0.1:8080/api")).toBeNull();
});

test("a saved token or server reaches the one shared client at once", () => {
  const api = client("http://127.0.0.1:1", "");
  const other = api;
  api.setToken(new Secret("new"));
  api.setBase("http://localhost:2/");
  expect(other.hasToken()).toBe(true);
  expect(other.authFor("http://localhost:2/api/x")).toBe("Bearer new");
  expect(Bun.inspect(other)).not.toContain('"new"');
  expect(JSON.stringify(other)).not.toContain('"new"');
});

test("encodes like encodeURIComponent", () => {
  expect(encodeUriComponent("image/png")).toBe("image%2Fpng");
  expect(encodeUriComponent("a b&c=d?é")).toBe("a%20b%26c%3Dd%3F%C3%A9");
  expect(encodeUriComponent("-_.!~*'()Az09")).toBe("-_.!~*'()Az09");
  expect(encodeUriComponent("2026-01-01T00:00:00.000Z")).toBe("2026-01-01T00%3A00%3A00.000Z");
  for (const s of ["image/png", "a b&c=d?é", "2026-01-01T00:00:00.000Z"]) {
    expect(encodeUriComponent(s)).toBe(encodeURIComponent(s));
  }
});

test("a typed server becomes an origin or a readable error", () => {
  expect(serverOrigin(" https://notes.example/api/x?y ")).toEqual({ ok: true, data: "https://notes.example" });
  expect(serverOrigin("http://10.0.0.2:8080/")).toEqual({ ok: true, data: "http://10.0.0.2:8080" });
  expect(serverOrigin("ftp://notes.example")).toEqual({ ok: false, error: "use an http:// or https:// address." });
  expect(serverOrigin("notes.example")).toEqual({ ok: false, error: "enter a full address, e.g. https://api.example.com" });
  expect(serverOrigin("")).toEqual({ ok: false, error: "enter a full address, e.g. https://api.example.com" });
});

test("only a 401 reads as a rejected token", () => {
  expect(isTokenRejected({ t: "tokenRejected", url: "u" })).toBe(true);
  expect(isTokenRejected({ t: "api", status: 403, code: "UNAUTHORIZED", message: "m" })).toBe(true);
  expect(isTokenRejected({ t: "status", status: 401, url: "u", body: "" })).toBe(true);
  expect(isTokenRejected({ t: "status", status: 500, url: "u", body: "" })).toBe(false);
  expect(isTokenRejected({ t: "network", url: "u", message: "offline" })).toBe(false);
});

test("unit tests always run under the guard", () => {
  expect(policyFromEnv()).toBe("loopbackOnly");
});

test("a request off the machine is refused and recorded before any socket", async () => {
  const c = new HttpClient("loopbackOnly");
  for (const url of [PROD_API_URL, "https://example.com/api/sync/pull", "http://localhost.example.com/", "http://192.168.1.10:8080/health"]) {
    const r = await c.request(url, { method: "GET", headers: {}, timeoutMs: 1000 });
    expect(!r.ok && r.error.t === "guard" && r.error.error.t === "notLoopback").toBe(true);
  }
  expect(c.blocked().length).toBe(4);
  expect(c.requests()).toBe(0);
  const bad = await c.request("nonsense", { method: "GET", headers: {}, timeoutMs: 1000 });
  expect(!bad.ok && bad.error.t === "guard" && bad.error.error.t === "badUrl").toBe(true);
});

test("a dev run is refused the production server before any socket", async () => {
  expect(forDev("open", true)).toBe("noProduction");
  expect(forDev("open", false)).toBe("open");
  expect(forDev("loopbackOnly", true)).toBe("loopbackOnly");
  const c = new HttpClient("noProduction");
  const push = `${PROD_API_URL}/api/sync/push`;
  for (const url of [PROD_API_URL, push]) {
    const r = await c.request(url, { method: "POST", headers: {}, timeoutMs: 1000 });
    expect(!r.ok && r.error.t === "guard" && r.error.error.t === "production").toBe(true);
  }
  expect(c.blocked()).toEqual([PROD_API_URL, push]);
  expect(c.requests()).toBe(0);
  expect(c.check("http://10.0.0.2:8080/health").ok).toBe(true);
  expect(!allows("noProduction", push) && allows("noProduction", "https://example.com/")).toBe(true);
  expect(!allows("loopbackOnly", "https://example.com/") && allows("open", push)).toBe(true);
});

function serveOnce(response: string): { origin: string; stop: () => void } {
  const server = Bun.listen<undefined>({
    hostname: "127.0.0.1",
    port: 0,
    socket: {
      data: (socket) => {
        socket.write(response);
        socket.end();
      },
    },
  });
  return { origin: `http://127.0.0.1:${String(server.port)}`, stop: () => server.stop(true) };
}

test("a loopback request goes through and is counted", async () => {
  const s = serveOnce("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok");
  const c = new HttpClient("loopbackOnly");
  const r = await c.request(`${s.origin}/health`, { method: "GET", headers: {}, timeoutMs: 5000 });
  if (!r.ok) {
    throw new Error("sends");
  }
  expect(await r.data.text()).toBe("ok");
  expect(c.requests()).toBe(1);
  expect(c.blocked()).toEqual([]);
  s.stop();
});

test("a redirect off the machine is not followed", async () => {
  const s = serveOnce("HTTP/1.1 302 Found\r\nLocation: https://example.com/elsewhere\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
  const c = new HttpClient("loopbackOnly");
  const r = await c.request(`${s.origin}/x`, { method: "GET", headers: {}, timeoutMs: 5000 });
  if (!r.ok) {
    throw new Error("sends");
  }
  expect(r.data.status).toBe(302);
  expect(c.blocked()).toEqual(["https://example.com/elsewhere"]);
  s.stop();
});

test("the server constants keep the values the other apps use", () => {
  expect(PROD_API_URL).toBe("https://0x2e82a.tailc92ff8.ts.net:8443");
  expect(PUBLIC_URL).toBe("https://twozero-api.wq0x2e82a.com");
  expect(LOCAL_API_URL).toBe("http://localhost:8080");
  for (const url of ["http://localhost:8080", "https://localhost:8443", "http://127.0.0.1:9", "https://[::1]:7000"]) {
    expect(isLoopbackUrl(url)).toBe(true);
  }
  expect(isLoopbackUrl("ftp://localhost/x")).toBe(false);
});

test("only loopback origins survive", () => {
  expect(loopbackOrigin("http://127.0.0.1:4321")).toBe("http://127.0.0.1:4321");
  expect(loopbackOrigin("http://localhost:9999/api/x?y=1")).toBe("http://localhost:9999");
  expect(loopbackOrigin("http://[::1]:7000")).toBe("http://[::1]:7000");
  expect(loopbackOrigin("https://example.com")).toBe(LOCAL_API_URL);
  expect(loopbackOrigin("http://localhost.evil.com")).toBe(LOCAL_API_URL);
  expect(loopbackOrigin("file:///etc/passwd")).toBe(LOCAL_API_URL);
  expect(loopbackOrigin("not a url")).toBe(LOCAL_API_URL);
  expect(isLoopbackUrl("http://localhost:8080/health")).toBe(true);
  expect(isLoopbackUrl(PROD_API_URL)).toBe(false);
  expect(isLoopbackUrl("http://127.0.0.1.example.com")).toBe(false);
  expect(isLoopbackUrl("")).toBe(false);
});

test("the server resolves in the documented order", () => {
  expect(resolveApiUrl(null, null, null, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl(null, null, null, true)).toBe(LOCAL_API_URL);
  expect(resolveApiUrl(null, null, "http://10.0.0.2:8080", true)).toBe("http://10.0.0.2:8080");
  expect(resolveApiUrl(null, " https://notes.example ", "http://10.0.0.2:8080", false)).toBe("http://10.0.0.2:8080");
  expect(resolveApiUrl(null, " https://notes.example ", null, false)).toBe("https://notes.example");
  expect(resolveApiUrl(null, "  ", null, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl("http://127.0.0.1:4321", "https://notes.example", null, false)).toBe("http://127.0.0.1:4321");
  expect(resolveApiUrl(PROD_API_URL, PROD_API_URL, null, false)).toBe(LOCAL_API_URL);
});

test("a dev run never resolves to the production server", () => {
  const spellings = [PROD_API_URL, `${PROD_API_URL}/api`, PROD_API_URL.replace("https://", "http://"), PROD_API_URL.toUpperCase().replace("HTTPS", "https"), PROD_API_URL.replace(".net:", ".net.:"), PUBLIC_URL, `${PUBLIC_URL}/api`];
  for (const url of spellings) {
    expect(isProductionUrl(url)).toBe(true);
    expect(resolveApiUrl(null, url, null, true)).toBe(LOCAL_API_URL);
    expect(resolveApiUrl(null, null, url, true)).toBe(LOCAL_API_URL);
    expect(resolveApiUrl(null, url, PROD_API_URL, true)).toBe(LOCAL_API_URL);
  }
  expect(resolveApiUrl(null, PROD_API_URL, null, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl(null, "https://notes.example", null, true)).toBe("https://notes.example");
  for (const url of ["https://notes.example", LOCAL_API_URL, "https://example.com/twozero-api.wq0x2e82a.com", ""]) {
    expect(isProductionUrl(url)).toBe(false);
  }
});

test("a saved old domain means the tailnet url and the same server data", () => {
  expect(resolveApiUrl(null, PUBLIC_URL, null, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl(null, `${PUBLIC_URL}/`, null, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl(null, null, PUBLIC_URL, false)).toBe(PROD_API_URL);
  expect(resolveApiUrl(null, PUBLIC_URL, null, true)).toBe(LOCAL_API_URL);
  expect(sameServer(PUBLIC_URL, PROD_API_URL)).toBe(true);
  expect(sameServer(PROD_API_URL, PROD_API_URL)).toBe(true);
  expect(sameServer("https://notes.example", PROD_API_URL)).toBe(false);
  expect(sameServer(LOCAL_API_URL, PROD_API_URL)).toBe(false);
});

test("public notes are shared from the public domain and a local server serves its own", () => {
  expect(shareBase(PROD_API_URL)).toBe(PUBLIC_URL);
  expect(shareBase(PUBLIC_URL)).toBe(PUBLIC_URL);
  expect(shareBase(LOCAL_API_URL)).toBe(LOCAL_API_URL);
  expect(shareBase("http://127.0.0.1:4321")).toBe("http://127.0.0.1:4321");
});

test("the test preload refuses fetch off loopback", async () => {
  let refused = "";
  try {
    await fetch("https://api.openai.com/v1/responses");
  } catch (e) {
    refused = e instanceof Error ? e.message : "";
  }
  expect(refused).toContain("refused off loopback");
});
