import { expect, test } from "bun:test";
import { chmodSync, mkdtempSync, readFileSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { mode } from "../../src/store/fsx";
import { KEYS, SettingsFile, TEMPLATE, defaultSettings, parseSettings, problemText, setInText, setSetting, settingsEqual } from "../../src/store/settings";

function parsed(text: string): ReturnType<typeof parseSettings> {
  return parseSettings(text);
}

test("the template parses to the defaults and has every key", () => {
  const p = parsed(TEMPLATE);
  expect(p.ok && settingsEqual(p.data.settings, defaultSettings())).toBe(true);
  expect(p.ok ? p.data.unknown : null).toEqual([]);
  for (const key of KEYS.filter((k) => k !== "api_token")) {
    const name = key.split(".").pop() ?? key;
    expect(TEMPLATE.includes(`\n${name} = `)).toBe(true);
  }
});

test("values are read and secrets stay secret", () => {
  const text = TEMPLATE.replace('server_url = ""', 'server_url = "http://127.0.0.1:9/some/path"')
    .replace('openai_api_key = ""', 'openai_api_key = " tok-123 "')
    .replace("labels = 1", "labels = 2")
    .replace('images = "auto"', 'images = "blocks"');
  const p = parsed(text);
  if (!p.ok) {
    throw new Error(problemText(p.error));
  }
  const s = p.data.settings;
  expect(s.serverUrl).toBe("http://127.0.0.1:9");
  expect(s.openaiApiKey.expose()).toBe("tok-123");
  expect(s.graph.labels).toBe(2);
  expect(s.display.images).toBe("blocks");
  expect(JSON.stringify(s).includes("tok-123")).toBe(false);
  expect(String(s.openaiApiKey).includes("tok-123")).toBe(false);
});

function problem(text: string): string {
  const p = parsed(text);
  return p.ok ? "" : problemText(p.error);
}

test("a token left in the file by an older version is ignored without a word", () => {
  const p = parsed(TEMPLATE.replace('openai_api_key = ""', 'api_token = "left-behind"\nopenai_api_key = ""'));
  expect(p.ok && settingsEqual(p.data.settings, defaultSettings())).toBe(true);
  expect(p.ok ? p.data.unknown : null).toEqual([]);
  expect(JSON.stringify(p)).not.toContain("left-behind");
  expect(setInText(TEMPLATE, "api_token", "x").ok).toBe(false);
});

test("a problem names its line", () => {
  expect(problem(TEMPLATE.replace('server_url = ""', "server_url = 5"))).toBe("settings.toml:2: server_url: expected a string");
  const broken = parsed(TEMPLATE.replace('model = "gpt-6-luna"', "model = gpt-6-luna"));
  expect(broken.ok ? 0 : broken.error.line).toBe(6);
  expect(problem(TEMPLATE.replace('effort = "low"', 'effort = "max"'))).toBe("settings.toml:7: refine.effort: expected one of none | low | medium | high");
  expect(problem(TEMPLATE.replace("labels = 1", "labels = 7"))).toBe("settings.toml:20: graph.labels: expected a whole number from 0 to 2");
  expect(problem(TEMPLATE.replace('server_url = ""', 'server_url = "ftp://x"'))).toBe("settings.toml:2: server_url: use an http:// or https:// address.");
});

test("unknown keys are listed with their line", () => {
  const text = `${TEMPLATE}colour = "red"\n`.replace("[display]\n", "[display]\nfont = 3\n");
  const p = parsed(text);
  expect(p.ok ? p.data.unknown : null).toEqual([[10, "display.font"], [24, "graph.colour"]]);
});

test("set edits one line and keeps every comment", () => {
  const w1 = setInText(TEMPLATE, "openai_api_key", "sk-test-1");
  expect(w1.ok ? w1.data : "").toBe(TEMPLATE.replace('openai_api_key = ""', 'openai_api_key = "sk-test-1"'));
  const w2 = setInText(w1.ok ? w1.data : "", "graph.tags", "false");
  expect(w2.ok && w2.data.includes("tags = false\n")).toBe(true);
  const w3 = setInText(w2.ok ? w2.data : "", "display.inline_max_rows", "12");
  expect(w3.ok && w3.data.includes("inline_max_rows = 12\n")).toBe(true);
  expect((w3.ok ? w3.data : "").split("\n").length).toBe(TEMPLATE.split("\n").length);
  const written = w3.ok ? w3.data : "";
  expect(setInText(written, "refine.effort", "max").ok).toBe(false);
  const unknown = setInText(written, "nope", "x");
  expect(!unknown.ok && unknown.error.includes("unknown setting")).toBe(true);
  expect(setInText(written, "graph.tags", "yes").ok).toBe(false);
  const without = TEMPLATE.replace('line_numbers = "off"       # off | absolute | relative\n', "");
  const added = setInText(without, "display.line_numbers", "relative");
  const p = parsed(added.ok ? added.data : "");
  expect(p.ok ? p.data.settings.display.lineNumbers : "").toBe("relative");
});

test("icons are nerd or ascii and set by their short name", () => {
  const without = TEMPLATE.replace('icons = "nerd"             # nerd (Nerd Font symbols) | ascii (no symbol font needed)\n', "");
  expect(without.includes("icons")).toBe(false);
  const added = setInText(without, "icons", "ascii");
  expect(added.ok && added.data.includes("[display]") && added.data.includes('icons = "ascii"')).toBe(true);
  const kept = setInText(TEMPLATE, "display.icons", "ascii");
  expect(kept.ok && kept.data.includes('icons = "ascii"             # nerd (Nerd Font symbols)')).toBe(true);
  const refused = setInText(TEMPLATE, "icons", "emoji");
  expect(!refused.ok && refused.error.includes("nerd | ascii")).toBe(true);
});

test("the file keeps the last good values and is tightened", () => {
  const dir = mkdtempSync(join(tmpdir(), "raven-settings-"));
  const path = join(dir, "settings.toml");
  const opened = SettingsFile.open(path);
  if (!opened.ok) {
    throw new Error("opens");
  }
  const [file, loaded] = opened.data;
  expect(readFileSync(path, "utf8")).toBe(TEMPLATE);
  expect(mode(path)).toBe(0o600);
  expect(loaded.notices).toEqual([]);
  expect(setSetting(path, "openai_api_key", "good").ok).toBe(true);
  const r1 = file.reload();
  expect(r1.ok && r1.data.changed).toBe(true);
  expect(file.current.openaiApiKey.expose()).toBe("good");
  writeFileSync(path, TEMPLATE.replace('openai_api_key = ""', 'openai_api_key = "unterminated'));
  const r2 = file.reload();
  expect(r2.ok && !r2.data.changed && r2.data.problem?.line).toBe(3);
  expect(file.current.openaiApiKey.expose()).toBe("good");
  writeFileSync(path, `${TEMPLATE}odd = 1\n`);
  chmodSync(path, 0o644);
  const r3 = file.reload();
  expect(r3.ok && r3.data.changed).toBe(true);
  expect(r3.ok ? r3.data.notices : null).toEqual(["settings.toml was readable by others; it is owner-only (0600) again", "settings.toml:23: unknown setting graph.odd (ignored)"]);
  expect(mode(path)).toBe(0o600);
  const r4 = file.reload();
  expect(r4.ok ? r4.data.notices : null).toEqual([]);
});

test("a broken file at launch gives the defaults", () => {
  const dir = mkdtempSync(join(tmpdir(), "raven-settings-"));
  const path = join(dir, "settings.toml");
  writeFileSync(path, 'server_url = "http://127.0.0.1:1"\nopenai_api_key = 7\n');
  const opened = SettingsFile.open(path);
  if (!opened.ok) {
    throw new Error("opens");
  }
  const [file, loaded] = opened.data;
  expect(settingsEqual(file.current, defaultSettings())).toBe(true);
  expect(loaded.notices[loaded.notices.length - 1]).toBe("settings.toml:2: openai_api_key: expected a string");
  expect(readFileSync(path, "utf8").includes("openai_api_key = 7")).toBe(true);
});
