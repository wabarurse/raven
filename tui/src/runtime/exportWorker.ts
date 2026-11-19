import { existsSync, mkdtempSync, rmSync, statSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { basename, dirname, extname, join } from "node:path";
import type { ExportEvent, ExportRequest } from "../app/export";
import { buildNoteHtml } from "../core/export/html";
import { errorText } from "../result";
import { desktopBinary, resolvePath, type Printer } from "./printer";
import { run } from "./files/ops";

const PRINT_TIMEOUT_MS = 60_000;

function isDir(path: string): boolean {
  try {
    return statSync(path).isDirectory();
  } catch {
    return false;
  }
}

function isFile(path: string): boolean {
  try {
    return statSync(path).isFile();
  } catch {
    return false;
  }
}

function withHtmlExtension(path: string): string {
  const name = basename(path);
  const ext = extname(name);
  const stem = ext === "" || ext === name ? name : name.slice(0, -ext.length);
  return join(dirname(path), `${stem}.html`);
}

export async function printPdf(binary: string, html: string, out: string): Promise<string | null> {
  const scratch = mkdtempSync(join(tmpdir(), `raven-tui-print-${String(process.pid)}-`));
  try {
    const input = join(scratch, "print-input.html");
    writeFileSync(input, html);
    const child = Bun.spawn([binary, "--print-pdf", input, out], {
      env: { ...process.env, RAVEN_USER_DATA_DIR: join(scratch, "print-app"), RAVEN_TEST_API_URL: "http://127.0.0.1:1", RAVEN_HEADLESS: "1" },
      stdin: "ignore",
      stdout: "ignore",
      stderr: "ignore",
    });
    const timer = setTimeout(() => child.kill(), PRINT_TIMEOUT_MS);
    const code = await child.exited;
    clearTimeout(timer);
    if (child.signalCode !== null) {
      return "the desktop app took too long to print";
    }
    if (code !== 0) {
      return `the desktop app could not print it (exit status: ${String(code)})`;
    }
    return isFile(out) ? null : "the desktop app wrote no pdf";
  } catch (e) {
    return `${binary}: ${errorText(e)}`;
  } finally {
    rmSync(scratch, { recursive: true, force: true });
  }
}

function openInBrowser(printer: Printer, path: string): boolean {
  const o = printer.opener;
  if (o.t === "none") {
    return false;
  }
  const program = o.t === "program" ? o.program : process.platform === "darwin" ? "open" : "xdg-open";
  return run(program, [path]).ok;
}

export async function exportNote(printer: Printer, request: ExportRequest): Promise<ExportEvent> {
  const typed = resolvePath(printer, request.path);
  if (request.path.trim().endsWith("/") || isDir(typed)) {
    return { t: "failed", error: `that is a folder: ${typed}` };
  }
  const binary = desktopBinary(printer);
  const target = binary !== null ? typed : withHtmlExtension(typed);
  if (isDir(target)) {
    return { t: "failed", error: `that is a folder: ${target}` };
  }
  if (existsSync(target) && !request.replace) {
    return { t: "exists", request, path: target };
  }
  const parent = dirname(target);
  if (parent !== "" && !isDir(parent)) {
    return { t: "failed", error: `no such folder: ${parent}` };
  }
  const html = buildNoteHtml(request.id, request.title, request.content, request.index);
  if (binary !== null) {
    const failed = await printPdf(binary, html, target);
    return failed === null ? { t: "pdf", path: target } : { t: "failed", error: failed };
  }
  try {
    writeFileSync(target, html);
  } catch (e) {
    return { t: "failed", error: `${errorText(e)}: ${target}` };
  }
  return { t: "html", path: target, opened: openInBrowser(printer, target) };
}
