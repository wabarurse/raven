import { spawn } from "node:child_process";
import { appendFileSync } from "node:fs";
import { err, ok, type Result } from "../result";

export const LOG_ENV = "RAVEN_TUI_OPEN_LOG";
export const OPENER_ENV = "RAVEN_TUI_OPENER";

export type FileOpener = { t: "system" } | { t: "program"; program: string } | { t: "none" };

export function fileOpenerFromEnv(value: string | null): FileOpener {
  if (value === null) {
    return { t: "system" };
  }
  return value === "none" ? { t: "none" } : { t: "program", program: value };
}

export type Opener = { t: "system" } | { t: "program"; program: string } | { t: "log"; path: string } | { t: "off" };

export function chooseOpener(log: string | null, confined: boolean, files: FileOpener): Opener {
  if (log !== null && log !== "") {
    return { t: "log", path: log };
  }
  if (files.t === "none") {
    return { t: "off" };
  }
  if (files.t === "program") {
    return { t: "program", program: files.program };
  }
  return confined ? { t: "off" } : { t: "system" };
}

function systemCommand(url: string): [string, string[]] {
  if (process.platform === "darwin") {
    return ["open", [url]];
  }
  if (process.platform === "win32") {
    return ["cmd", ["/C", "start", "", url]];
  }
  return ["xdg-open", [url]];
}

export function openUrl(opener: Opener, url: string): Result<null, string> {
  if (!(url.startsWith("https://") || url.startsWith("http://"))) {
    return err(`not a web address: ${url}`);
  }
  if (opener.t === "off") {
    return ok(null);
  }
  if (opener.t === "log") {
    try {
      appendFileSync(opener.path, `${url}\n`);
      return ok(null);
    } catch (e) {
      return err(e instanceof Error ? e.message : String(e));
    }
  }
  const [program, args] = opener.t === "program" ? [opener.program, [url]] : systemCommand(url);
  try {
    const child = spawn(program, args, { stdio: "ignore", detached: false });
    child.on("error", () => undefined);
    return ok(null);
  } catch (e) {
    return err(e instanceof Error ? e.message : String(e));
  }
}
