import { expect, test } from "bun:test";
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import type { ExportRequest } from "../../src/app/export";
import { NoteIndex } from "../../src/core/knowledge";
import { exportNote } from "../../src/runtime/exportWorker";
import { DESKTOP_BIN_NAME, defaultDir, desktopBinary, resolvePath, type Printer } from "../../src/runtime/printer";

function printer(dir: string): Printer {
  return { desktopBin: "none", opener: { t: "none" }, home: dir, pathVar: null, cwd: join(dir, "cwd") };
}

function request(path: string, replace: boolean): ExportRequest {
  return { id: "n1", title: "Two lines", content: "hello1\nhello2", index: NoteIndex.empty(), path, replace };
}

const temp = (): string => mkdtempSync(join(tmpdir(), "raven-export-"));

test("paths resolve against home and the starting directory", () => {
  const dir = temp();
  const p = printer(dir);
  expect(resolvePath(p, "~/a.pdf")).toBe(join(dir, "a.pdf"));
  expect(resolvePath(p, " b.pdf ")).toBe(join(dir, "cwd/b.pdf"));
  expect(resolvePath(p, "/tmp/c.pdf")).toBe("/tmp/c.pdf");
  expect(defaultDir(p)).toBe("~");
  mkdirSync(join(dir, "Downloads"));
  expect(defaultDir(p)).toBe("~/Downloads");
});

test("the desktop binary is the one named or none", () => {
  const dir = temp();
  const p = printer(dir);
  expect(desktopBinary(p)).toBeNull();
  expect(desktopBinary({ ...p, desktopBin: join(dir, "missing") })).toBeNull();
  const binary = join(dir, DESKTOP_BIN_NAME);
  writeFileSync(binary, "");
  expect(desktopBinary({ ...p, desktopBin: binary })).toBe(binary);
  const found = desktopBinary({ ...p, desktopBin: null, pathVar: dir }) ?? "";
  expect(found === binary || found.startsWith("/Applications")).toBe(true);
});

test("without a desktop app the html is saved and an existing file is asked about", async () => {
  const dir = temp();
  const p = printer(dir);
  const saved = join(dir, "out.html");
  expect(await exportNote(p, request("~/out.pdf", false))).toEqual({ t: "html", path: saved, opened: false });
  const html = readFileSync(saved, "utf8");
  expect(html.startsWith("<!doctype html>")).toBe(true);
  expect(html.includes("hello1") && html.includes("hello2")).toBe(true);
  const again = request("~/out.pdf", false);
  expect(await exportNote(p, again)).toEqual({ t: "exists", request: again, path: saved });
  expect((await exportNote(p, request("~/out.pdf", true))).t).toBe("html");
  expect((await exportNote(p, request("~/nowhere/out.pdf", false))).t).toBe("failed");
  expect((await exportNote(p, request("~/", false))).t).toBe("failed");
});

test("a binary prints through --print-pdf on a data dir of its own and the html opens through the opener", async () => {
  const dir = temp();
  const script = (name: string, body: string): string => {
    const path = join(dir, name);
    writeFileSync(path, `#!/bin/sh\n${body}\n`);
    chmodSync(path, 0o755);
    return path;
  };
  const log = join(dir, "call.log");
  const fake = script(DESKTOP_BIN_NAME, `echo "$1|$RAVEN_USER_DATA_DIR|$RAVEN_TEST_API_URL|$RAVEN_HEADLESS" > ${log}\ncp "$2" "$3"`);
  const p: Printer = { ...printer(dir), desktopBin: fake };
  const out = join(dir, "note.pdf");
  expect(await exportNote(p, request("~/note.pdf", false))).toEqual({ t: "pdf", path: out });
  expect(readFileSync(out, "utf8")).toContain("hello1");
  const fields = readFileSync(log, "utf8").trim().split("|");
  expect(fields[0]).toBe("--print-pdf");
  expect((fields[1] ?? "").includes("raven-tui-print-") && (fields[1] ?? "").endsWith("print-app")).toBe(true);
  expect([fields[2], fields[3]]).toEqual(["http://127.0.0.1:1", "1"]);
  expect(existsSync(dirname(fields[1] ?? "/x/y"))).toBe(false);
  const failing = script("failing", "exit 3");
  expect((await exportNote({ ...p, desktopBin: failing }, request("~/other.pdf", false))).t).toBe("failed");
  const opened = join(dir, "opened.log");
  const opener = script("opener", `echo "$1" > ${opened}`);
  const page = join(dir, "page.html");
  expect(await exportNote({ ...p, desktopBin: "none", opener: { t: "program", program: opener } }, request("~/page.pdf", false))).toEqual({ t: "html", path: page, opened: true });
  for (let i = 0; i < 200 && !existsSync(opened); i++) {
    await Bun.sleep(25);
  }
  expect(readFileSync(opened, "utf8").trim()).toBe(page);
});
