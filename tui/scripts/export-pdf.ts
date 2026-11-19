import { existsSync } from "node:fs";
import { dirname, join } from "node:path";

const tui = join(dirname(import.meta.path), "..");
const binary = process.env.RAVEN_TUI_TEST_DESKTOP_BIN ?? join(tui, "..", "desktop", "src-tauri", "target", "debug", "raven-desktop");
if (!existsSync(binary)) {
  process.stderr.write(`test:tui:pdf · no desktop binary at ${binary}.\n  build it (cd desktop && npx tauri build --debug --no-bundle) or set RAVEN_TUI_TEST_DESKTOP_BIN.\n`);
  process.exit(1);
}
process.stdout.write(`test:tui:pdf · printing with ${binary}\n`);
const run = Bun.spawn([process.execPath, "test", "test/pty/export_pdf.test.ts"], { cwd: tui, env: { ...process.env, RAVEN_TUI_TEST_DESKTOP_BIN: binary }, stdout: "inherit", stderr: "pipe" });
const err = await new Response(run.stderr).text();
process.stderr.write(err);
const code = await run.exited;
const skipped = Number(/^\s*(\d+) skip/mu.exec(err)?.[1] ?? "0");
process.exit(code !== 0 || skipped > 0 ? 1 : 0);
