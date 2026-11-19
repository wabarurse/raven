import { expect, test } from "bun:test";
import { chmodSync, existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { EXPORTED, SAVED_HTML, SAVED_HTML_OPENED } from "../../src/app/export";
import { EXPORT_PROMPT, NOTE } from "../../src/app/screens/ids";
import { EXPORT_LABEL, EXPORT_REPLACE_LABEL } from "../../src/app/screens/strip";
import { desktopBinary } from "../../src/runtime/printer";
import { advance, ex, key, newNote, screen, stored, typeText } from "../kit/drive";
import { append } from "../kit/files";
import { Harness, net } from "../kit/harness";

const LINE1 = "hello1 wab194";
const LINE2 = "hello2 wab194";

function script(h: Harness, name: string, body: string): string {
  const path = join(h.dir, name);
  writeFileSync(path, `#!/bin/sh\n${body}\n`);
  chmodSync(path, 0o755);
  return path;
}

function twoLines(): Harness {
  const h = Harness.withNotes(120, 40);
  newNote(h);
  typeText(h, `${LINE1}\n${LINE2}`);
  advance(h, 800);
  expect(stored(h, "new note (1)")).toBe(`${LINE1}\n${LINE2}`);
  return h;
}

const promptPath = (h: Harness): string => (h.app.export.prompt === null ? "" : h.app.export.prompt.path);

async function enter(h: Harness): Promise<void> {
  key(h, "enter");
  await net(h);
}

async function waitForLine(path: string): Promise<string> {
  for (let i = 0; i < 1000; i++) {
    if (existsSync(path)) {
      const text = readFileSync(path, "utf8");
      if (text.endsWith("\n")) {
        return text;
      }
    }
    await Bun.sleep(10);
  }
  throw new Error(`${path} was never written`);
}

test("export pdf keeps each typed line on its own line", async () => {
  const h = twoLines();
  const page = join(h.dir, "printed.html");
  const args = join(h.dir, "args.txt");
  h.printer.desktopBin = script(h, "raven-desktop", `echo "$1|$RAVEN_HEADLESS|$RAVEN_TEST_API_URL" > '${args}'\ncp "$2" '${page}'\necho '%PDF-stand-in' > "$3"`);
  ex(h, "export");
  expect(h.app.focus).toBe(EXPORT_PROMPT);
  expect(promptPath(h)).toBe("~/new note (1).pdf");
  const s = screen(h);
  expect(s.includes(EXPORT_LABEL.trimEnd()) && s.includes("~/new note (1).pdf")).toBe(true);
  await enter(h);
  const pdf = join(h.dir, "new note (1).pdf");
  expect(h.exports).toEqual([{ t: "pdf", path: pdf }]);
  expect(screen(h)).toContain(EXPORTED);
  expect(existsSync(pdf)).toBe(true);
  expect(h.app.focus).toBe(NOTE);
  expect(h.app.export.prompt === null && h.app.export.exporting === null).toBe(true);
  const html = readFileSync(page, "utf8");
  expect(html).toContain(`<p>${LINE1}<br />${LINE2}</p>`);
  expect(html).not.toContain(`${LINE1} ${LINE2}`);
  expect(html).toContain("<title>new note (1)</title>");
  expect(readFileSync(args, "utf8").trim()).toBe("--print-pdf|1|http://127.0.0.1:1");
});

test("without a desktop app the page is saved as html and opened in the browser", async () => {
  const h = twoLines();
  const opened = join(h.dir, "opened.txt");
  const browser = script(h, "browser", `echo "$1" > '${opened}.part' && mv '${opened}.part' '${opened}'`);
  expect(desktopBinary(h.printer)).toBeNull();
  h.printer.opener = { t: "program", program: browser };
  ex(h, "export");
  expect(promptPath(h)).toBe("~/new note (1).pdf");
  await enter(h);
  const page = join(h.dir, "new note (1).html");
  expect(h.exports).toEqual([{ t: "html", path: page, opened: true }]);
  expect(screen(h)).toContain(SAVED_HTML_OPENED);
  expect(existsSync(join(h.dir, "new note (1).pdf"))).toBe(false);
  expect(readFileSync(page, "utf8")).toContain(`<p>${LINE1}<br />${LINE2}</p>`);
  expect((await waitForLine(opened)).trim()).toBe(page);
  h.printer.opener = { t: "none" };
  ex(h, "export");
  typeText(h, "~/second.pdf");
  await enter(h);
  expect(screen(h)).toContain(SAVED_HTML);
  expect(existsSync(join(h.dir, "second.html"))).toBe(true);
});

test("the path prompt edits, cancels and asks before writing over a file", async () => {
  const h = twoLines();
  ex(h, "export");
  expect(h.app.focus).toBe(EXPORT_PROMPT);
  key(h, "esc");
  expect(h.app.export.prompt).toBeNull();
  expect(h.app.focus).toBe(NOTE);
  expect(h.exports).toEqual([]);
  ex(h, "export");
  typeText(h, "~/nowhere/out.pdX");
  key(h, "backspace");
  typeText(h, "f");
  expect(promptPath(h)).toBe("~/nowhere/out.pdf");
  await enter(h);
  expect(h.exports[h.exports.length - 1]?.t).toBe("failed");
  expect(screen(h)).toContain("failed to export pdf");
  ex(h, "export");
  expect(promptPath(h)).toBe("~/nowhere/new note (1).pdf");
  typeText(h, "~/out.pdf");
  await enter(h);
  const page = join(h.dir, "out.html");
  expect(h.exports[h.exports.length - 1]?.t).toBe("html");
  writeFileSync(page, "kept");
  ex(h, "export");
  typeText(h, "~/out.pdf");
  await enter(h);
  expect(h.exports[h.exports.length - 1]?.t).toBe("exists");
  expect(readFileSync(page, "utf8")).toBe("kept");
  expect(h.app.focus).toBe(EXPORT_PROMPT);
  expect(screen(h)).toContain(EXPORT_REPLACE_LABEL);
  typeText(h, "x");
  expect(screen(h)).not.toContain(EXPORT_REPLACE_LABEL);
  key(h, "backspace");
  expect(screen(h)).toContain(EXPORT_REPLACE_LABEL);
  await enter(h);
  expect(h.exports[h.exports.length - 1]?.t).toBe("html");
  expect(readFileSync(page, "utf8").startsWith("<!doctype html>")).toBe(true);
});

test("a print that fails says so and the text typed since the last save is exported", async () => {
  const h = twoLines();
  h.printer.desktopBin = script(h, "raven-desktop", "exit 3");
  ex(h, "export");
  await enter(h);
  expect(h.exports[h.exports.length - 1]?.t).toBe("failed");
  expect(screen(h)).toContain("failed to export pdf");
  expect(existsSync(join(h.dir, "new note (1).pdf"))).toBe(false);
  h.printer.desktopBin = "none";
  append(h);
  typeText(h, "\nhello3");
  ex(h, "export");
  expect(stored(h, "new note (1)")).toBe(`${LINE1}\n${LINE2}\nhello3`);
  await enter(h);
  expect(readFileSync(join(h.dir, "new note (1).html"), "utf8")).toContain(`<p>${LINE1}<br />${LINE2}<br />hello3</p>`);
});
