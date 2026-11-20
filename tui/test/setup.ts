import { isLoopbackUrl } from "../src/net/server";

process.env.RAVEN_TUI_LOOPBACK_ONLY = "1";

const realFetch = globalThis.fetch;

function target(input: string | URL | Request): string {
  if (typeof input === "string") {
    return input;
  }
  if (input instanceof URL) {
    return input.href;
  }
  return input.url;
}

const guarded = Object.assign(
  (input: string | URL | Request, init?: RequestInit): Promise<Response> => {
    const url = target(input);
    if (!isLoopbackUrl(url)) {
      return Promise.reject(new Error(`test fetch refused off loopback: ${url}`));
    }
    return realFetch(input, init);
  },
  { preconnect: realFetch.preconnect },
);

globalThis.fetch = guarded;
