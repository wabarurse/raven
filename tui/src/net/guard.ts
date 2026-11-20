import { envVar } from "../store/paths";
import { err, ok, type Result } from "../result";
import { isLoopbackUrl, isProductionUrl } from "./server";

export type Policy = "open" | "loopbackOnly" | "noProduction";

export function policyFromEnv(): Policy {
  return envVar("RAVEN_TUI_LOOPBACK_ONLY") === "1" ? "loopbackOnly" : "open";
}

export function forDev(p: Policy, isDev: boolean): Policy {
  return isDev && p === "open" ? "noProduction" : p;
}

export function allows(p: Policy, url: string): boolean {
  if (p === "open") {
    return true;
  }
  if (p === "loopbackOnly") {
    return isLoopbackUrl(url);
  }
  return !isProductionUrl(url);
}

export type NetError = { t: "notLoopback"; url: string } | { t: "production"; url: string } | { t: "badUrl"; url: string } | { t: "http"; message: string };

export function netErrorText(e: NetError): string {
  switch (e.t) {
    case "notLoopback":
      return `blocked a request to ${e.url}: this run may only reach loopback`;
    case "production":
      return `blocked a request to ${e.url}: a dev run (IS_DEV) never reaches the production server`;
    case "badUrl":
      return `invalid url: ${e.url}`;
    case "http":
      return e.message;
  }
}

export type HttpInit = { method: string; headers: Record<string, string>; body?: string | Uint8Array; timeoutMs: number; signal?: AbortSignal };

export type HttpFailure = { t: "guard"; error: NetError } | { t: "network"; message: string };

function signalFor(init: HttpInit): AbortSignal | undefined {
  const parts: AbortSignal[] = [];
  if (init.timeoutMs > 0) {
    parts.push(AbortSignal.timeout(init.timeoutMs));
  }
  if (init.signal !== undefined) {
    parts.push(init.signal);
  }
  return parts.length === 0 ? undefined : AbortSignal.any(parts);
}

export class HttpClient {
  readonly policy: Policy;
  sent = 0;
  blockedUrls: string[] = [];

  constructor(policy: Policy) {
    this.policy = policy;
  }

  check(url: string): Result<URL, NetError> {
    let parsed: URL;
    try {
      parsed = new URL(url);
    } catch {
      return err({ t: "badUrl", url });
    }
    if (!allows(this.policy, parsed.href)) {
      this.blockedUrls.push(url);
      return err(this.policy === "noProduction" ? { t: "production", url } : { t: "notLoopback", url });
    }
    return ok(parsed);
  }

  async request(url: string, init: HttpInit): Promise<Result<Response, HttpFailure>> {
    const checked = this.check(url);
    if (!checked.ok) {
      return err({ t: "guard", error: checked.error });
    }
    this.sent += 1;
    let target = checked.data.href;
    for (let hop = 0; hop < 10; hop++) {
      let res: Response;
      try {
        res = await fetch(target, {
          method: init.method,
          headers: init.headers,
          body: init.body,
          redirect: this.policy === "open" ? "follow" : "manual",
          signal: signalFor(init),
        });
      } catch (e) {
        const name = e instanceof Error ? e.name : "";
        const message = name === "TimeoutError" || name === "AbortError" ? "timed out" : e instanceof Error ? e.message : String(e);
        return err({ t: "network", message });
      }
      if (this.policy !== "open" && res.status >= 300 && res.status < 400) {
        const location = res.headers.get("location");
        if (location === null) {
          return ok(res);
        }
        const next = new URL(location, target).href;
        if (!allows(this.policy, next)) {
          this.blockedUrls.push(next);
          return ok(res);
        }
        target = next;
        continue;
      }
      return ok(res);
    }
    return err({ t: "network", message: "too many redirects" });
  }

  requests(): number {
    return this.sent;
  }

  blocked(): string[] {
    return [...this.blockedUrls];
  }
}
