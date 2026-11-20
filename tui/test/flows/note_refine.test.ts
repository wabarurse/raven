import { expect, test } from "bun:test";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { REFINE_SYSTEM_PROMPT } from "../../../shared/notesEngine/src/refine";
import { HIGHLIGHT_MORE, WRITE_FIRST } from "../../src/app/refine/state";
import { bar as stripBar, REFINED as BAR_REFINED, type Bar } from "../../src/app/screens/strip";
import { advance, click, draw, event, ex, key, open, runCommand, screen, settle, stored, text, typeText, vim } from "../kit/drive";
import { FakeOpenAi } from "../kit/fakeOpenai";
import { set } from "../kit/graph";
import { connectRefine, Harness, refineUntil } from "../kit/harness";
import { cellOf, editorRows, selected, styleAt, textArea } from "../kit/look";

const ROUGH = "met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings";
const REFINED = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
const KEPT = "## roadmap meeting with sam\n- we need to ship **sync** first.\n---\n## to do\n- [ ] ask jess about settings.\n";
const CHECKING = "checking your api key…";
const NO_KEY = "add openai_api_key to ~/.raven/settings.toml (:settings).";
const WORKING = "refining with gpt-6-luna…";
const KEY = "sk-proj-scripted";

const openais: FakeOpenAi[] = [];
const startOpenai = (): FakeOpenAi => {
  const o = FakeOpenAi.start();
  openais.push(o);
  return o;
};
const stopAll = (): void => {
  for (const o of openais.splice(0)) {
    o.stop();
  }
};
const guarded = (body: () => Promise<void>) => async (): Promise<void> => {
  try {
    await body();
  } finally {
    stopAll();
  }
};

const withKey = (notes: [string, string][], openai: FakeOpenAi): Harness => {
  const h = Harness.withNotes(120, 40, notes);
  set(h, "openai_api_key", KEY);
  connectRefine(h, openai.url());
  return h;
};
const bar = (h: Harness): Bar | null => (h.app.note === null ? null : stripBar(h.app, h.app.note));
const barText = (h: Harness): string => bar(h)?.text ?? "";
const refined = (h: Harness): Promise<void> => refineUntil(h, "the refine to land", (x) => barText(x) === BAR_REFINED);
const failed = async (h: Harness): Promise<string> => {
  await refineUntil(h, "the refine to fail", (x) => bar(x)?.error ?? false);
  return barText(h);
};
const shimmering = (h: Harness): string[] => {
  draw(h);
  const area = textArea(h);
  const plain = h.app.theme.bg;
  return editorRows(h).flatMap((row, i) => (row.trim() !== "" && styleAt(h, area.x, area.y + i).bg !== plain ? [row.trimEnd()] : []));
};
const filesHolding = (h: Harness, needle: string): string[] => {
  const found: string[] = [];
  const walk = (dir: string): void => {
    for (const name of readdirSync(dir)) {
      const path = join(dir, name);
      if (statSync(path).isDirectory()) {
        walk(path);
      } else if (readFileSync(path).includes(needle)) {
        found.push(path);
      }
    }
  };
  walk(h.dir);
  return found;
};
const editorSets = (h: Harness, pairs: [string, string][]): void => {
  h.editor = () => {
    for (const [k, v] of pairs) {
      set(h, k, v);
    }
  };
};

test("a refine without a key says where to add one", guarded(async () => {
  const openai = startOpenai();
  const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
  connectRefine(h, openai.url());
  open(h, "Roadmap");
  vim(h, "R");
  await refineUntil(h, "the refusal", (x) => barText(x) === NO_KEY);
  expect(screen(h)).toContain(NO_KEY);
  expect(bar(h)?.error).toBe(true);
  expect(text(h)).toBe(ROUGH);
  expect(stored(h, "Roadmap")).toBe(ROUGH);
  expect(openai.calls()).toEqual([]);
  key(h, "esc");
  expect(bar(h)).toBeNull();
  expect(screen(h)).not.toContain(NO_KEY);
}));

test("a refine keeps running in the background while you work on another note", guarded(async () => {
  const openai = startOpenai();
  openai.reply(REFINED);
  openai.hold();
  const h = withKey([["Roadmap", ROUGH], ["Groceries", "milk eggs"]], openai);
  open(h, "Roadmap");
  expect(screen(h)).toContain("need too ship");
  vim(h, "R");
  await refineUntil(h, "the key check to start", (x) => barText(x) === CHECKING);
  expect(screen(h)).toContain(CHECKING);
  const job = h.app.refine.manager.job(h.app.note?.id ?? "");
  expect(job?.state.phase).toBe("loading");
  expect(shimmering(h).join("\n")).toBe(ROUGH);
  const [column, row] = cellOf(h, "met w/");
  const lit: number[] = [];
  for (let i = 0; i < 14; i++) {
    settle(h);
    const before = h.frames;
    advance(h, 100);
    expect(h.app.needsDraw()).toBe(true);
    settle(h);
    expect(h.frames).toBe(before + 1);
    lit.push(styleAt(h, column, row).bg);
  }
  expect(lit.some((v, i) => i > 0 && v !== lit[i - 1])).toBe(true);
  settle(h);
  event(h, { t: "tick" });
  expect(h.app.needsDraw()).toBe(false);
  open(h, "Groceries");
  expect(bar(h)).toBeNull();
  expect(screen(h)).not.toContain(CHECKING);
  expect(shimmering(h)).toEqual([]);
  expect(h.app.nextDeadline()).toBeNull();
  openai.release();
  await refineUntil(h, "the toast", (x) => screen(x).includes("refined “Roadmap” — it’s in the note"));
  expect(stored(h, "Roadmap")).toBe(ROUGH);
  open(h, "Roadmap");
  expect(barText(h)).toBe(BAR_REFINED);
  const s = screen(h);
  expect(s.includes("refined") && s.includes("revert")).toBe(true);
  expect(s).not.toContain("refining with");
  expect(shimmering(h)).toEqual([]);
  expect(text(h)).toBe(KEPT);
  advance(h, 800);
  expect(stored(h, "Roadmap")).toBe(KEPT);
  vim(h, "GA now<Esc>");
  advance(h, 800);
  expect(stored(h, "Roadmap")).toBe(`${KEPT} now`);
  vim(h, "u");
  expect(bar(h)).not.toBeNull();
  vim(h, "u");
  expect(bar(h)).toBeNull();
  expect(text(h)).toBe(ROUGH);
  advance(h, 800);
  expect(stored(h, "Roadmap")).toBe(ROUGH);
}));

test("one call per refine, refine again, then revert", guarded(async () => {
  const blob = "went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place";
  const structured = "## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.";
  const structuredKept = "## market\n- went to the market and bought apples and pears.\n---\n## party\n- called mom about the party on saturday; we decided on the park near her place.\n";
  const openai = startOpenai();
  openai.reply(structured);
  const h = withKey([["Saturday", blob]], openai);
  open(h, "Saturday");
  vim(h, "R");
  expect([WORKING, CHECKING, "starting gpt-6-luna…"]).toContain(barText(h));
  await refined(h);
  const calls = openai.completions();
  expect(calls.length).toBe(1);
  const call = calls[0];
  if (call === undefined) {
    throw new Error("no completion");
  }
  expect([call.method, call.path]).toEqual(["POST", "/v1/responses"]);
  expect(call.authorization).toBe("Bearer sk-proj-scripted");
  const body = call.body;
  const fields = body !== null && typeof body === "object" && !Array.isArray(body) ? Object.keys(body) : [];
  expect(fields).toEqual(["model", "instructions", "input", "reasoning", "max_output_tokens", "store", "stream"]);
  expect(body).toMatchObject({ model: "gpt-6-luna", reasoning: { effort: "low" }, max_output_tokens: 16_000, store: false, stream: true });
  expect(call.instructions()).toBe(REFINE_SYSTEM_PROMPT);
  expect(call.roles()).toEqual(["user"]);
  expect(call.prompt().endsWith(blob)).toBe(true);
  expect(JSON.stringify(body)).not.toContain(KEY);
  const checks = openai.checks();
  expect(checks.length).toBe(1);
  expect([checks[0]?.path, checks[0]?.apiKey()]).toEqual(["/v1/models/gpt-6-luna", KEY]);
  expect(text(h)).toBe(structuredKept);
  advance(h, 800);
  expect(stored(h, "Saturday")).toBe(structuredKept);
  expect(bar(h)?.usage).toBe("gpt-6-luna · 1 712 in · 1 540 out · $0.0009");
  expect(screen(h)).toContain("1 712 in · 1 540 out · $0.0009");
  openai.reply("## Something else\n\n- other");
  openai.setUsage(12_431, 8_000, 2_210);
  vim(h, "R");
  await refineUntil(h, "the second refine", (x) => openai.completions().length === 2 && barText(x).startsWith(BAR_REFINED));
  expect(openai.checks().length).toBe(1);
  expect(bar(h)?.usage).toBe("gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016");
  vim(h, "u");
  expect(bar(h)).toBeNull();
  expect(text(h)).toBe(structuredKept);
  advance(h, 800);
  expect(stored(h, "Saturday")).toBe(structuredKept);
}));

test("highlighted text refines on its own and the rest of the note is untouched", guarded(async () => {
  const list = "milk eggs bread and also call the dentist tomorrow about the appointment";
  const refinedList = "- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment";
  const openai = startOpenai();
  openai.reply(refinedList);
  openai.hold();
  const h = withKey([["Errands", `keep this line\n${list}`]], openai);
  open(h, "Errands");
  expect(screen(h)).toContain("milk eggs bread");
  vim(h, "GV");
  vim(h, "R");
  await refineUntil(h, "the refine to start", (x) => barText(x) === CHECKING);
  expect(shimmering(h)).toEqual([list]);
  openai.release();
  await refined(h);
  expect(text(h)).toBe(`keep this line\n${refinedList}`);
  advance(h, 800);
  expect(stored(h, "Errands")).toBe(`keep this line\n${refinedList}`);
  const prompt = openai.completions()[0]?.prompt() ?? "";
  expect(prompt).toContain(list);
  expect(prompt).not.toContain("keep this line");
  const [column, row] = cellOf(h, "revert");
  click(h, column, row);
  expect(bar(h)).toBeNull();
  expect(text(h)).toBe(`keep this line\n${list}`);
  advance(h, 800);
  expect(stored(h, "Errands")).toBe(`keep this line\n${list}`);
}));

test("a long note is refined in chunks, one completion each", guarded(async () => {
  const words = ["alpha", "bravo", "charlie"];
  const paragraph = (w: string): string => `${w} wrote this line about the plan`.repeat(500);
  const note = words.map(paragraph).join("\n\n");
  expect([...paragraph("alpha")].length).toBe(18_000);
  const openai = startOpenai();
  for (const w of words) {
    openai.reply(`## ${w}\n\n${paragraph(w)}`);
  }
  const h = withKey([["Long", note]], openai);
  open(h, "Long");
  vim(h, "R");
  await refined(h);
  const calls = openai.completions();
  expect(calls.length).toBe(3);
  calls.forEach((call, i) => {
    const w = words[i] ?? "";
    const prompt = call.prompt();
    expect(prompt).toContain(paragraph(w));
    for (const other of words.filter((o) => o !== w)) {
      expect(prompt).not.toContain(`${other} wrote`);
    }
    expect(call.instructions()).toBe(REFINE_SYSTEM_PROMPT);
  });
  const body = text(h);
  const at = (w: string): number => body.indexOf(`## ${w}`);
  expect(at("alpha") >= 0 && at("alpha") < at("bravo") && at("bravo") < at("charlie")).toBe(true);
  expect(bar(h)?.usage).toBe("gpt-6-luna · 5 136 in · 4 620 out · $0.0028");
  vim(h, "u");
  expect(text(h)).toBe(note);
}));

test("each failure says what to do", guarded(async () => {
  const QUOTA = '{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","param":null,"code":"insufficient_quota"}}';
  const LIMITED = '{"error":{"message":"Rate limit reached","type":"requests","param":null,"code":"rate_limit_exceeded"}}';
  const cases: [string, (o: FakeOpenAi, h: Harness) => void, string][] = [
    ["a key openai does not know (401)", (o) => o.refuseKey(KEY), "openai did not accept that api key."],
    ["a model the key cannot use (404)", (_, h) => set(h, "refine.model", "gpt-7-nova"), "this key cannot use gpt-7-nova."],
    ["no credit left (429 insufficient_quota)", (o) => o.failCompletions([429, QUOTA]), "the openai account is out of credit."],
    ["the rate limit (429)", (o) => o.failCompletions([429, LIMITED]), "openai's rate limit was hit — try again in a moment."],
    ["an outage (503)", (o) => o.failCompletions([503, ""]), "openai is having trouble — try again in a moment."],
    ["an answer cut short", (o) => o.endStreamsWith('{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}'), "the answer was cut short — the note is too long for one rewrite."],
    ["a stream that stops before the end", (o) => o.endStreamsWith(null), "the connection to openai dropped before the answer was finished."],
  ];
  for (const [, arrange, sentence] of cases) {
    const openai = startOpenai();
    openai.reply(REFINED);
    const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
    set(h, "openai_api_key", KEY);
    arrange(openai, h);
    connectRefine(h, openai.url());
    open(h, "Roadmap");
    vim(h, "R");
    expect(await failed(h)).toBe(sentence);
    expect(screen(h)).toContain(sentence);
    expect(text(h)).toBe(ROUGH);
    key(h, "esc");
    expect(bar(h)).toBeNull();
  }
  const closed = Bun.listen({ hostname: "127.0.0.1", port: 0, socket: { data: () => undefined } });
  const port = closed.port;
  closed.stop(true);
  const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
  set(h, "openai_api_key", KEY);
  connectRefine(h, `http://127.0.0.1:${port}`);
  open(h, "Roadmap");
  vim(h, "R");
  const message = await failed(h);
  expect(message.startsWith("could not reach openai: ")).toBe(true);
  expect(message.includes(KEY) || message.includes("127.0.0.1")).toBe(false);
  expect(text(h)).toBe(ROUGH);
}));

test("refine on a running refine cancels it and esc does too", guarded(async () => {
  const openai = startOpenai();
  openai.reply(REFINED);
  openai.hold();
  const h = withKey([["Roadmap", ROUGH]], openai);
  open(h, "Roadmap");
  vim(h, "R");
  await refineUntil(h, "the refine to start", (x) => barText(x) === CHECKING);
  vim(h, "R");
  expect(bar(h)).toBeNull();
  expect(h.refineSent.some((r) => r.t === "cancel")).toBe(true);
  expect(shimmering(h)).toEqual([]);
  openai.release();
  await openai.waitFor("the cancelled run to pass the key check", (o) => o.waiting() === 0);
  vim(h, "R");
  await refined(h);
  expect(text(h)).toBe(KEPT);
  expect(openai.completions().length).toBe(1);
  key(h, "esc");
  expect(bar(h)).toBeNull();
  expect(text(h)).toBe(KEPT);
  openai.reply("## again\n\n- other");
  openai.hold();
  vim(h, "R");
  await openai.waitFor("the completion to be asked for", (o) => o.waiting() === 1);
  await refineUntil(h, "the bar", (x) => barText(x) === WORKING);
  key(h, "esc");
  expect(bar(h)).toBeNull();
  openai.release();
  expect(text(h)).toBe(KEPT);
}));

test("an empty note and a few highlighted words are refused, and a note being read goes live", guarded(async () => {
  const openai = startOpenai();
  openai.reply(REFINED);
  const h = withKey([["Empty", "   \n"], ["Roadmap", ROUGH]], openai);
  open(h, "Empty");
  vim(h, "R");
  expect(screen(h)).toContain("write something first");
  expect(h.app.shell.toasts.some((t) => t.text === WRITE_FIRST)).toBe(true);
  expect(bar(h)).toBeNull();
  open(h, "Roadmap");
  vim(h, "ggvll");
  vim(h, "R");
  await refined(h);
  const first = openai.completions()[0]?.prompt() ?? "";
  expect(first).toContain("need too ship sync first");
  expect(first).not.toContain("todo ask jess");
  vim(h, "u");
  expect(text(h)).toBe(ROUGH);
  vim(h, "Go");
  typeText(h, "ok then");
  vim(h, "<Esc>V");
  vim(h, "R");
  expect(h.app.shell.toasts.some((t) => t.text === HIGHLIGHT_MORE)).toBe(true);
  expect(bar(h)).toBeNull();
  expect(openai.completions().length).toBe(1);
  vim(h, "<Esc>");
  expect(selected(h)).toBeNull();
  runCommand(h, "note.mode_reading");
  expect(h.app.note?.editor.mode()).toBe("reading");
  openai.reply(REFINED);
  vim(h, "R");
  expect(h.app.note?.editor.mode()).toBe("live");
  await refineUntil(h, "the second refine", (x) => barText(x).startsWith(BAR_REFINED));
  expect(openai.completions().length).toBe(2);
}));

test("a key from the environment is used, never stored, and a save does not override it", guarded(async () => {
  const openai = startOpenai();
  openai.reply(REFINED);
  const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
  set(h, "openai_api_key", "sk-proj-in-the-file");
  connectRefine(h, openai.url(), "sk-proj-from-env");
  expect(h.app.refine.keyFromEnv).toBe(true);
  open(h, "Roadmap");
  vim(h, "R");
  await refined(h);
  expect(openai.completions()[0]?.apiKey()).toBe("sk-proj-from-env");
  expect(filesHolding(h, "sk-proj-from-env")).toEqual([]);
  vim(h, "u");
  expect(text(h)).toBe(ROUGH);
  editorSets(h, [["openai_api_key", "sk-proj-saved-later"]]);
  runCommand(h, "settings.edit");
  expect(h.refineSent.some((r) => r.t === "configure")).toBe(false);
  openai.reply(REFINED);
  vim(h, "R");
  await refined(h);
  expect(openai.completions()[1]?.apiKey()).toBe("sk-proj-from-env");
}));

test("a key or model saved in settings.toml is used without a restart", guarded(async () => {
  const openai = startOpenai();
  openai.addModel("gpt-6-sol");
  const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
  connectRefine(h, openai.url());
  open(h, "Roadmap");
  vim(h, "R");
  await refineUntil(h, "the refusal", (x) => barText(x) === NO_KEY);
  key(h, "esc");
  editorSets(h, [["openai_api_key", KEY]]);
  runCommand(h, "settings.edit");
  expect(h.refineSent.some((r) => r.t === "configure")).toBe(true);
  openai.reply(REFINED);
  vim(h, "R");
  await refined(h);
  expect(text(h)).toBe(KEPT);
  expect(openai.completions()[0]?.apiKey()).toBe(KEY);
  expect(openai.completions()[0]?.body).toMatchObject({ model: "gpt-6-luna" });
  vim(h, "u");
  editorSets(h, [["refine.model", "gpt-6-sol"], ["refine.effort", "medium"]]);
  runCommand(h, "settings.edit");
  expect(h.app.refine.manager.name()).toBe("gpt-6-sol");
  openai.reply(REFINED);
  openai.hold();
  vim(h, "R");
  await openai.waitFor("the key check", (o) => o.waiting() === 1 && o.checks().length === 2);
  await refineUntil(h, "the bar", (x) => barText(x) === CHECKING);
  openai.release();
  await refined(h);
  expect(openai.checks().map((c) => c.path)).toEqual(["/v1/models/gpt-6-luna", "/v1/models/gpt-6-sol"]);
  expect(openai.completions()[1]?.body).toMatchObject({ model: "gpt-6-sol", reasoning: { effort: "medium" } });
  expect(bar(h)?.usage).toBe("gpt-6-sol · 1 712 in · 1 540 out");
  vim(h, "u");
  editorSets(h, [["openai_api_key", ""]]);
  runCommand(h, "settings.edit");
  const sent = openai.calls().length;
  vim(h, "R");
  await refineUntil(h, "the refusal", (x) => barText(x) === NO_KEY);
  expect(openai.calls().length).toBe(sent);
}));

test("under the loopback guard the real openai api is out of reach", async () => {
  const h = Harness.withNotes(120, 40, [["Roadmap", ROUGH]]);
  set(h, "openai_api_key", KEY);
  connectRefine(h, null);
  open(h, "Roadmap");
  vim(h, "R");
  expect(await failed(h)).toBe("could not reach openai: blocked a request to https://api.openai.com/v1/models/gpt-6-luna: this run may only reach loopback");
  expect(text(h)).toBe(ROUGH);
});
