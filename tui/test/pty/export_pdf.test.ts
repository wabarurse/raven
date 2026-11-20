import { expect, test } from "bun:test";
import { existsSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { pdfLines } from "../kit/pdfLines";
import { keys, quit, startWithNote, tempDirs } from "../kit/ptyMain";

const temp = tempDirs();
const EXPORT = ":export\r";
const lines = (token: string): [string, string] => [`hello1 ${token}`, `hello2 ${token}`];
const DESKTOP = process.env.RAVEN_TUI_TEST_DESKTOP_BIN ?? "";

test("without a desktop app export saves the page as html", async () => {
  const [line1, line2] = lines("wab194");
  const data = temp();
  const s = await startWithNote(data, {}, [line1, line2]);
  s.send(EXPORT);
  await s.waitForText("export pdf to: ~/new note (1).pdf");
  s.send(keys.ENTER);
  await s.waitForText("saved as html");
  const html = readFileSync(join(data.path, "new note (1).html"), "utf8");
  expect(html).toContain(`<p>${line1}<br />${line2}</p>`);
  expect(existsSync(join(data.path, "new note (1).pdf"))).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 30_000);

test.if(DESKTOP !== "")("export pdf keeps each typed line on its own line (RAVEN_TUI_TEST_DESKTOP_BIN)", async () => {
  expect(statSync(DESKTOP).isFile()).toBe(true);
  const token = `wab194-${process.pid}`;
  const [line1, line2] = lines(token);
  const data = temp();
  const s = await startWithNote(data, { RAVEN_DESKTOP_BIN: DESKTOP }, [line1, line2]);
  s.send(EXPORT);
  await s.waitForText("export pdf to: ~/new note (1).pdf");
  s.send(keys.ENTER);
  const started = Date.now();
  for (;;) {
    const screen = s.screen();
    if (screen.includes("note exported as pdf")) {
      break;
    }
    expect(screen).not.toContain("failed to export pdf");
    if (Date.now() - started > 90_000) {
      throw new Error(`the export never finished:\n${screen}`);
    }
    await Bun.sleep(20);
  }
  const pdf = readFileSync(join(data.path, "new note (1).pdf"));
  expect(pdf.subarray(0, 4).toString()).toBe("%PDF");
  const printed = await pdfLines(new Uint8Array(pdf));
  const at = printed.indexOf(line1);
  expect(at).toBeGreaterThanOrEqual(0);
  expect(printed[at + 1]).toBe(line2);
  expect(printed.some((l) => l.includes(`${line1} ${line2}`))).toBe(false);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
}, 120_000);
