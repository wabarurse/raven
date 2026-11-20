import { expect, test } from "bun:test";
import { readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { binary } from "../kit/bin";
import { keys, quit, seedNotes, start, tempDirs } from "../kit/ptyMain";
import type { Session } from "../kit/pty";
import { f3, generatedNotes, longNote, PERF, Timings } from "./corpus";

const perf = test.if(PERF);
const temp = tempDirs();
const say = (line: string): void => {
  process.stdout.write(`perf · ${line}\n`);
};

const statsOf = (path: string): Record<string, unknown> => {
  const parsed: unknown = JSON.parse(readFileSync(path, "utf8"));
  return typeof parsed === "object" && parsed !== null ? Object.fromEntries(Object.entries(parsed)) : {};
};
const num = (v: unknown): number => (typeof v === "number" ? v : Number.NaN);

const ps = (pid: number, field: string): string => new TextDecoder().decode(Bun.spawnSync(["ps", "-o", `${field}=`, "-p", String(pid)]).stdout).trim();
const cpuSeconds = (pid: number): number => {
  const parts = ps(pid, "time").split(":").map(Number);
  return parts.reduce((a, b) => a * 60 + b, 0);
};

const atRest = async (s: Session, ms: number): Promise<number> => {
  let len = s.raw().length;
  let quiet = Date.now();
  while (Date.now() - quiet < ms) {
    await Bun.sleep(20);
    if (s.raw().length !== len) {
      len = s.raw().length;
      quiet = Date.now();
    }
  }
  return len;
};

perf("the binary", async () => {
  const [bin] = binary();
  say(`binary: ${bin ?? ""} ${((statSync(bin ?? "").size) / (1024 * 1024)).toFixed(2)} MB (budget 15 MB)`);
  const data = temp();
  seedNotes(data, Array.from({ length: 1000 }, (_, n): [string, string] => [`note number ${String(n).padStart(4, "0")}`, longNote(40)]));
  const first: number[] = [];
  const listed: number[] = [];
  const spawned: number[] = [];
  for (let run = 0; run < 15; run++) {
    const stats = join(data.path, `stats-${run}.json`);
    const began = performance.now();
    const s = start(data, 200, 60, { RAVEN_TUI_STATS_FILE: stats });
    await s.waitFor("the list", (t) => t.includes("note number 0999"), 30_000);
    spawned.push(performance.now() - began);
    await quit(s);
    expect(await s.waitExit()).toBe(0);
    const st = statsOf(stats);
    first.push(num(st.firstFrameMs));
    listed.push(num(st.firstListedFrameMs));
  }
  const [a, b, c] = [new Timings(first), new Timings(listed), new Timings(spawned.slice(1))];
  say(`launch, 1 000 notes, 200x60, 15 runs: main() to first frame median ${a.median().toFixed(2)} ms, worst ${a.worst().toFixed(2)} ms; to the frame with the list median ${b.median().toFixed(2)} ms; spawn to the list read off the pty median ${c.median().toFixed(2)} ms, worst ${c.worst().toFixed(2)} ms (budget 50 ms)`);
}, 600_000);

perf("the real binary typing in a 10 000-line note", async () => {
  const data = temp();
  seedNotes(data, [["long", longNote(10_000)]]);
  const stats = join(data.path, "stats.json");
  const s = start(data, 200, 60, { RAVEN_TUI_STATS_FILE: stats });
  await s.waitForText("1 note", 30_000);
  s.send(keys.ENTER);
  await s.waitForText("NORMAL  ln 1", 30_000);
  s.send("G");
  await Bun.sleep(300);
  s.send("o");
  for (let i = 0; i < 400; i++) {
    s.send("abcdefghij"[i % 10] ?? "a");
    await Bun.sleep(5);
  }
  await atRest(s, 500);
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  const st = statsOf(stats);
  const frames = num(st.frames);
  say(`real binary in a pty, 10 000 lines, 200x60: ${frames} frames, average ${f3(num(st.drawTotalMs) / frames)} ms, worst ${f3(num(st.drawMaxMs))} ms (budget 2 ms average)`);
}, 600_000);

perf("memory with 5 000 notes and an idle app", async () => {
  const data = temp();
  seedNotes(data, generatedNotes().map((n): [string, string] => [n.title, n.content]));
  const s = start(data, 200, 60);
  await s.waitForText("5000 notes", 60_000);
  s.send(keys.ENTER);
  await atRest(s, 1500);
  const rssNote = Number(ps(s.pid(), "rss")) / 1024;
  s.send("i");
  await s.waitForText("INSERT");
  s.send("typing a few words");
  await s.waitForText("typing a few words");
  const written = await atRest(s, 1500);
  const from = cpuSeconds(s.pid());
  await Bun.sleep(5000);
  const used = cpuSeconds(s.pid()) - from;
  const wroteIdle = s.raw().length - written;
  await quit(s);
  expect(await s.waitExit()).toBe(0);
  say(`memory, 5 000 notes listed and indexed, one note open: RSS ${rssNote.toFixed(1)} MB (budget 80 MB live)`);
  say(`idle app, a note open in live preview, 5 s watched: ${used.toFixed(2)} s of CPU, ${wroteIdle} bytes written (budget 0 %)`);
}, 600_000);
