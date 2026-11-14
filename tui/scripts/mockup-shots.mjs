// mockup-pick (throwaway): screenshots of the design gallery for the owner.
//
//   node tui/scripts/mockup-shots.mjs [out-dir]     (default: evidence-raven-tui/mockups)
//
// Runs the gallery's pty test (`tests/pty/mockup.rs`) with RAVEN_TUI_EVIDENCE_DIR, which keeps
// every variant's screen as HTML (each cell with its colours, read back through a terminal
// emulator), then has Playwright's Chromium photograph each page. Line height is 1 so half
// blocks join up the way they do in a terminal. Delete with the gallery.

import { execFileSync } from 'node:child_process';
import { mkdirSync, readdirSync, rmSync } from 'node:fs';
import { join, resolve } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = resolve(fileURLToPath(new URL('../..', import.meta.url)));
const out = resolve(root, process.argv[2] ?? 'evidence-raven-tui/mockups');
const scratch = join(tmpdir(), `raven-mockup-shots-${process.pid}`);
mkdirSync(out, { recursive: true });

execFileSync(
  'cargo',
  ['test', '--manifest-path', join(root, 'tui/Cargo.toml'), '-p', 'raven-tui', '--test', 'pty', 'mockup', '--', '--test-threads=1'],
  { stdio: 'inherit', env: { ...process.env, RAVEN_TUI_EVIDENCE_DIR: scratch } },
);

const { chromium } = await import(pathToFileURL(join(root, 'node_modules/@playwright/test/index.mjs')).href);
const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1500, height: 900 }, deviceScaleFactor: 2 });
const pages = join(scratch, 'mockups');
let count = 0;
for (const name of readdirSync(pages).filter((file) => file.endsWith('.html')).sort()) {
  await page.goto(pathToFileURL(join(pages, name)).href);
  await page.addStyleTag({
    content: 'pre { display: inline-block; line-height: 18px !important; font-size: 13px !important; } pre span { display: inline-block; width: 1ch; height: 18px; overflow: hidden; vertical-align: top; }',
  });
  // A half block is two pixels, top and bottom: paint them as such so no font gap shows.
  await page.evaluate(() => {
    for (const span of document.querySelectorAll('pre span')) {
      const text = span.textContent;
      if (text !== '▀' && text !== '▄') continue;
      const style = getComputedStyle(span);
      const [top, bottom] = text === '▀' ? [style.color, style.backgroundColor] : [style.backgroundColor, style.color];
      span.style.background = `linear-gradient(${top} 50%, ${bottom} 50%)`;
      span.style.color = 'transparent';
    }
  });
  await page.locator('pre').screenshot({ path: join(out, name.replace(/\.html$/, '.png')) });
  count += 1;
}
await browser.close();
rmSync(scratch, { recursive: true, force: true });
console.log(`${count} screenshots in ${out}`);
