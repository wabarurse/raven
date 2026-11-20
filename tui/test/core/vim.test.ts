import { expect, test } from "bun:test";
import type { Rope } from "../../src/core/rope";
import { TextBuffer, type Buffer, type Group, type Transaction, type Undone } from "../../src/core/vim/buffer";
import { Vim, type Effect } from "../../src/core/vim/engine";
import { parseKeys } from "../../src/core/vim/key";
import { SHIFT_R_IS_REFINE, type AppKey } from "../../src/core/vim/parse";
import { CHARWISE, MemoryClipboard, register, Registers, LINEWISE } from "../../src/core/vim/registers";
import { parseEx, parseSubstitute } from "../../src/core/vim/ex";
import { translate, compile, expandReplacement } from "../../src/core/vim/search";
import { addToNumber, findNumber } from "../../src/core/vim/ops";

class Recording implements Buffer {
  inner: TextBuffer;
  groups: Group[] = [];

  constructor(text: string) {
    this.inner = new TextBuffer(text);
  }

  text(): string {
    return this.inner.text();
  }

  steps(): number {
    return this.inner.undoDepth();
  }

  rope(): Rope {
    return this.inner.rope();
  }

  apply(tx: Transaction): void {
    this.groups.push(tx.group);
    this.inner.apply(tx);
  }

  undo(): Undone | null {
    return this.inner.undo();
  }

  redo(): Undone | null {
    return this.inner.redo();
  }
}

function setup(text: string): [Recording, Vim] {
  return [new Recording(text), new Vim()];
}

function keys(vim: Vim, buf: Recording, k: string): Effect[] {
  return vim.feedKeys(buf, parseKeys(k));
}

function oneStep(text: string, setupKeys: string, k: string): void {
  const [buf, vim] = setup(text);
  keys(vim, buf, setupKeys);
  const before = buf.text();
  const steps = buf.steps();
  keys(vim, buf, k);
  const after = buf.text();
  expect(after).not.toBe(before);
  expect(`${k}:${String(buf.steps())}`).toBe(`${k}:${String(steps + 1)}`);
  keys(vim, buf, "u");
  expect(buf.text()).toBe(before);
  keys(vim, buf, "<C-r>");
  expect(buf.text()).toBe(after);
}

test("every kind of change is one undo step", () => {
  const text = 'alpha beta gamma\n  delta epsilon\nzeta eta theta 7\n\niota (kappa) "lambda"\nmu';
  for (const k of [
    "x", "5x", "dw", "d3w", "dd", "3dd", "dG", "D", "cwnew<Esc>", "ccwhole line<Esc>", "Cend<Esc>", "ifoo<Esc>",
    "ifoo<CR>bar<CR>baz<Esc>", "Aappended<Esc>", "oopened<Esc>", "Oabove<Esc>", "3ix<Esc>", "3oline<Esc>", "yyp", "yy5p",
    "ywP", "J", "4J", "gJ", ">>", "3>>", "j<<", "gUiw", "g~~", "gUap", "~", "rX", "3rX", "r<CR>", "jj<C-a>", "vjd",
    "Vjjd", "vjc!<Esc>", "<C-v>jjIx<Esc>", "<C-v>jjAx<Esc>", "<C-v>jjld", "vj>", "vjU", "yiwwviwp", ":s/a/A/g<CR>",
    ":%s/a/A/g<CR>", ":%s/a/x\\ry/g<CR>", ":2,3d<CR>", ":1m$<CR>", ":%norm Ax<CR>", "gRover<Esc>", "4jda(",
    '4jci"new<Esc>', "dap",
  ]) {
    oneStep(text, "", k);
  }
});

test("an insert session is one step whatever is typed", () => {
  oneStep("abc", "", "ione<BS><BS>ly two<C-w>three<CR>four<C-u>five<Esc>");
  const [buf, vim] = setup("abc");
  keys(vim, buf, "ia<Esc>ib<Esc>ic<Esc>");
  expect(buf.text()).toBe("cbaabc");
  expect(buf.steps()).toBe(3);
  keys(vim, buf, "u");
  expect(buf.text()).toBe("baabc");
  keys(vim, buf, "uu");
  expect(buf.text()).toBe("abc");
  keys(vim, buf, "3<C-r>");
  expect(buf.text()).toBe("cbaabc");
});

test("transactions open a step only at a new command", () => {
  const [buf, vim] = setup("abc");
  keys(vim, buf, "ixyz<Esc>");
  expect(buf.groups).toEqual(["new", "join", "join"]);
  buf.groups = [];
  keys(vim, buf, "x");
  expect(buf.groups).toEqual(["new"]);
  buf.groups = [];
  keys(vim, buf, "ofoo<Esc>");
  expect(buf.groups[0]).toBe("new");
  expect(buf.groups.slice(1).every((g) => g === "join")).toBe(true);
});

test("dot is one step and undo after it takes back only the repeat", () => {
  const [buf, vim] = setup("a b c d e f");
  keys(vim, buf, "dw");
  const afterFirst = buf.text();
  keys(vim, buf, ".");
  expect(buf.text()).toBe("c d e f");
  keys(vim, buf, "u");
  expect(buf.text()).toBe(afterFirst);
  keys(vim, buf, "3.");
  expect(buf.text()).toBe("e f");
  keys(vim, buf, "u");
  expect(buf.text()).toBe(afterFirst);
  oneStep("one\ntwo", "A!<Esc>j", ".");
  oneStep("one two", "cwX<Esc>w", ".");
  oneStep("one two three", "3x", ".");
  oneStep("a\nb\nc\nd", "Vjd", ".");
});

test("a macro run is one step", () => {
  const [buf, vim] = setup("item 1\nitem 2\nitem 3\nitem 4");
  keys(vim, buf, "qaA!<Esc>0x<C-a>jq");
  const recorded = buf.text();
  expect(recorded).toBe("tem 2!\nitem 2\nitem 3\nitem 4");
  const steps = buf.steps();
  keys(vim, buf, "2@a");
  expect(buf.text()).toBe("tem 2!\ntem 3!\ntem 4!\nitem 4");
  expect(buf.steps()).toBe(steps + 1);
  keys(vim, buf, "u");
  expect(buf.text()).toBe(recorded);
  keys(vim, buf, "<C-r>");
  expect(buf.text()).toBe("tem 2!\ntem 3!\ntem 4!\nitem 4");
  keys(vim, buf, "u@@");
  expect(buf.steps()).toBe(steps + 1);
  keys(vim, buf, "u");
  expect(buf.text()).toBe(recorded);
});

test("undo and redo take counts and stop at the ends", () => {
  const [buf, vim] = setup("abcdef");
  keys(vim, buf, "xxxx");
  expect(buf.text()).toBe("ef");
  keys(vim, buf, "3u");
  expect(buf.text()).toBe("bcdef");
  keys(vim, buf, "2<C-r>");
  expect(buf.text()).toBe("def");
  let effects = keys(vim, buf, "10u");
  expect(buf.text()).toBe("abcdef");
  expect(effects).toEqual([]);
  effects = keys(vim, buf, "u");
  expect(effects).toContainEqual({ t: "bell" });
  expect(effects).toContainEqual({ t: "message", text: "Already at oldest change" });
  keys(vim, buf, "99<C-r>");
  expect(buf.text()).toBe("ef");
  effects = keys(vim, buf, "<C-r>");
  expect(effects).toContainEqual({ t: "message", text: "Already at newest change" });
  keys(vim, buf, "uX");
  const after = buf.text();
  keys(vim, buf, "<C-r>");
  expect(buf.text()).toBe(after);
});

test("ctrl-z undoes in normal mode and the insert run in insert mode", () => {
  let [buf, vim] = setup("abc");
  keys(vim, buf, "x<C-z>");
  expect(buf.text()).toBe("abc");
  [buf, vim] = setup("abc");
  keys(vim, buf, "Afoo<C-z>");
  expect(buf.text()).toBe("abc");
  expect(vim.mode()).toEqual({ t: "insert" });
  keys(vim, buf, "<C-y>");
  expect(buf.text()).toBe("abcfoo");
  keys(vim, buf, "<C-z>bar<Esc>");
  expect(buf.text()).toBe("abcbar");
  keys(vim, buf, "u");
  expect(buf.text()).toBe("abc");
});

test("cursor keys in insert mode split the undo step", () => {
  const [buf, vim] = setup("abc");
  keys(vim, buf, "ix<Left>y<Esc>");
  expect(buf.text()).toBe("yxabc");
  keys(vim, buf, "u");
  expect(buf.text()).toBe("xabc");
  keys(vim, buf, "u");
  expect(buf.text()).toBe("abc");
});

test("long sessions undo and redo step by step", () => {
  const commands = [
    "x", "dw", "dd", "p", "P", "ifoo<Esc>", "Abar<Esc>", "o<Esc>", "ox y<Esc>", "J", ">>", "<<", "~", "rZ", "w", "b",
    "j", "k", "G", "gg", "e", "cwq<Esc>", "yyp", "3x", ".", "u", "<C-r>", "gUiw", "vjd", "Vy", "<C-a>", "D", "$", "0",
    "2u", ":s/o/0/g<CR>", "@a", "2.", "S<Esc>", "ci(z<Esc>", "dap", "3<C-r>", "2@a", "Vjp", "gJ",
  ];
  const mask = (1n << 64n) - 1n;
  for (let seed = 1n; seed <= 16n; seed++) {
    const [buf, vim] = setup("one two three\n  four (five) six\nseven eight\n\nnine ten\neleven");
    vim.setRegister("a", register("xjA.\u{1b}", CHARWISE));
    const texts = [buf.text()];
    let rng = seed;
    for (let i = 0; i < 80; i++) {
      rng = (rng * 6364136223846793005n + 1442695040888963407n) & mask;
      const cmd = commands[Number((rng >> 33n) % BigInt(commands.length))] ?? "x";
      const depth = buf.steps();
      keys(vim, buf, cmd);
      if (vim.mode().t !== "normal") {
        keys(vim, buf, "<Esc>");
      }
      const now = buf.steps();
      if (now > depth && buf.inner.redoDepth() === 0 && !cmd.includes("<C-r>")) {
        expect(`${String(seed)} ${cmd} ${String(now)}`).toBe(`${String(seed)} ${cmd} ${String(depth + 1)}`);
        texts.length = depth + 1;
        texts.push(buf.text());
      } else {
        expect(`${String(seed)} ${cmd} ${buf.text()}`).toBe(`${String(seed)} ${cmd} ${texts[now] ?? ""}`);
      }
    }
    const top = buf.steps() + buf.inner.redoDepth();
    let depth = buf.steps();
    while (depth > 0) {
      keys(vim, buf, "u");
      depth -= 1;
      expect(buf.text()).toBe(texts[depth] ?? "");
    }
    expect(buf.steps()).toBe(0);
    for (let d = 1; d <= top && d < texts.length; d++) {
      keys(vim, buf, "<C-r>");
      expect(buf.text()).toBe(texts[d] ?? "");
    }
  }
});

test("the unnamed register is the clipboard", () => {
  let buf = new TextBuffer("one two\nthree");
  let vim = new Vim(new MemoryClipboard());
  vim.feedKeys(buf, parseKeys("yiw"));
  expect(vim.register('"')?.text).toBe("one");
  buf = new TextBuffer("ab");
  vim = new Vim(new MemoryClipboard("XY"));
  vim.feedKeys(buf, parseKeys("p"));
  expect(buf.text()).toBe("aXYb");
  buf = new TextBuffer("ab\ncd");
  vim = new Vim(new MemoryClipboard("new line\n"));
  vim.feedKeys(buf, parseKeys("p"));
  expect(buf.text()).toBe("ab\nnew line\ncd");
});

test("yanks and deletes reach the system clipboard", () => {
  const clip = new MemoryClipboard();
  const buf = new TextBuffer("one two\nthree");
  const vim = new Vim(clip);
  vim.feedKeys(buf, parseKeys("yy"));
  expect(clip.value).toBe("one two\n");
  vim.feedKeys(buf, parseKeys("x"));
  expect(clip.value).toBe("o");
  vim.feedKeys(buf, parseKeys('"ayw'));
  expect(clip.value).toBe("ne ");
  vim.feedKeys(buf, parseKeys('"_dd'));
  expect(clip.value).toBe("ne ");
  vim.feedKeys(buf, parseKeys('"+yy'));
  expect(clip.value).toBe("three\n");
});

test("raven keys come back as effects", () => {
  const [buf, vim] = setup("text [[link]] here");
  if (SHIFT_R_IS_REFINE) {
    expect(keys(vim, buf, "R")).toEqual([{ t: "app", key: { t: "refine" } }]);
    expect(buf.text()).toBe("text [[link]] here");
    expect(keys(vim, buf, "vlR")).toEqual([{ t: "app", key: { t: "refine" } }]);
    expect(vim.visual()).not.toBeNull();
    keys(vim, buf, "<Esc>");
  }
  const table: Array<[string, AppKey]> = [
    ["K", { t: "peek" }],
    ["Q", { t: "back" }],
    ["gd", { t: "followLink" }],
    ["gr", { t: "backlinks" }],
    ["gx", { t: "openUrl" }],
    ["<C-l>", { t: "toggleTask" }],
    ["<C-^>", { t: "alternateNote" }],
    ["ZZ", { t: "writeQuit" }],
    ["ZQ", { t: "quitDiscard" }],
    ["za", { t: "fold", c: "a" }],
    ["zM", { t: "fold", c: "M" }],
  ];
  for (const [k, key] of table) {
    expect(keys(vim, buf, k)).toEqual([{ t: "app", key }]);
  }
  expect(keys(vim, buf, ":refine<CR>")).toEqual([{ t: "app", key: { t: "refine" } }]);
  expect(buf.text()).toBe("text [[link]] here");
});

test("ex commands the engine does not run go to the host", () => {
  const [buf, vim] = setup("abc");
  const one = (k: string): { name: string; args: string; bang: boolean } => {
    const effects = keys(vim, buf, k);
    const e = effects[0];
    expect(effects.length).toBe(1);
    if (e === undefined || e.t !== "ex") {
      throw new Error(`not an ex effect: ${JSON.stringify(effects)}`);
    }
    return { name: e.cmd.name, args: e.cmd.args, bang: e.cmd.bang };
  };
  expect(one(":w<CR>").name).toBe("w");
  expect(one(":e Some note title<CR>")).toEqual({ name: "e", args: "Some note title", bang: false });
  expect(one(":q!<CR>")).toEqual({ name: "q", args: "", bang: true });
  expect(one(":set nu<CR>")).toEqual({ name: "set", args: "nu", bang: false });
  expect(keys(vim, buf, ":noh<CR>")).toEqual([{ t: "highlight", on: false }]);
  keys(vim, buf, ":<Up>");
  expect(vim.getCmdline()).toEqual([":", "noh"]);
  keys(vim, buf, "<Up>");
  expect(vim.getCmdline()).toEqual([":", "set nu"]);
  keys(vim, buf, "<Esc>");
  expect(vim.mode()).toEqual({ t: "normal" });
  expect(buf.text()).toBe("abc");
});

test("modes for the status row", () => {
  const [buf, vim] = setup("abc def");
  expect(vim.mode().t).toBe("normal");
  keys(vim, buf, "d");
  expect(vim.mode().t).toBe("operatorPending");
  expect(vim.pendingKeys()).toEqual([{ t: "char", c: "d" }]);
  keys(vim, buf, "<Esc>");
  expect(vim.mode().t).toBe("normal");
  keys(vim, buf, '"a2gU');
  expect(vim.mode().t).toBe("operatorPending");
  keys(vim, buf, "<Esc>i");
  expect(vim.mode().t).toBe("insert");
  keys(vim, buf, "<Esc>gR");
  expect(vim.mode().t).toBe("replace");
  keys(vim, buf, "<Esc>v");
  expect(vim.mode().t).toBe("visual");
  keys(vim, buf, "V");
  expect(vim.mode().t).toBe("visualLine");
  keys(vim, buf, "<C-v>");
  expect(vim.mode().t).toBe("visualBlock");
  keys(vim, buf, "<Esc>/");
  expect(vim.mode()).toEqual({ t: "cmdLine", kind: "/" });
  keys(vim, buf, "<Esc>qq");
  expect(vim.getRecording()).toBe("q");
  keys(vim, buf, "q");
  expect(vim.getRecording()).toBeNull();
  expect(buf.text()).toBe("abc def");
});

test("marks follow lines inserted and deleted above them", () => {
  const [buf, vim] = setup("a\nb\nc\nd");
  keys(vim, buf, "jjmaggOnew<Esc>");
  expect(vim.mark("a")).toEqual({ line: 3, col: 0 });
  keys(vim, buf, "gg2dd");
  expect(vim.mark("a")).toEqual({ line: 1, col: 0 });
  keys(vim, buf, "'add");
  expect(vim.mark("a")).toBeNull();
});

test("viewport keys", () => {
  let text = "";
  for (let i = 0; i < 100; i++) {
    text += `line ${String(i)}\n`;
  }
  const [buf, vim] = setup(text);
  vim.setViewport(10, 20);
  keys(vim, buf, "H");
  expect(vim.getCursor().line).toBe(10);
  keys(vim, buf, "L");
  expect(vim.getCursor().line).toBe(29);
  keys(vim, buf, "M");
  expect(vim.getCursor().line).toBe(19);
  keys(vim, buf, "3H");
  expect(vim.getCursor().line).toBe(12);
  keys(vim, buf, "<C-d>");
  expect([vim.getCursor().line, vim.getTop()]).toEqual([22, 20]);
  keys(vim, buf, "<C-u>");
  expect([vim.getCursor().line, vim.getTop()]).toEqual([12, 10]);
  keys(vim, buf, "zt");
  expect(vim.getTop()).toBe(12);
  keys(vim, buf, "zz");
  expect(vim.getTop()).toBe(2);
  keys(vim, buf, "zb");
  expect(vim.getTop()).toBe(0);
  keys(vim, buf, "50Gzt<C-e><C-e>");
  expect([vim.getTop(), vim.getCursor().line]).toEqual([51, 51]);
  keys(vim, buf, "<C-y>");
  expect(vim.getTop()).toBe(50);
});

test("markdown objects in visual mode and with dot", () => {
  let [buf, vim] = setup("a [[one]] b [[two]] c");
  keys(vim, buf, "fovily");
  expect(vim.register("0")?.text).toBe("one");
  keys(vim, buf, "cilX<Esc>ftw.");
  expect(buf.text()).toBe("a [[X]] b [[X]] c");
  [buf, vim] = setup("```\nlet a;\nlet b;\n```\nafter");
  keys(vim, buf, "jdic");
  expect(buf.text()).toBe("```\n```\nafter");
  keys(vim, buf, "u");
  expect(buf.text()).toBe("```\nlet a;\nlet b;\n```\nafter");
});

test("a failing command ends a macro", () => {
  const [buf, vim] = setup("xa1\nxa2\nb3\nxa4");
  keys(vim, buf, "qa0fax0jq");
  const effects = keys(vim, buf, "10@a");
  expect(effects).toContainEqual({ t: "bell" });
  expect(buf.text()).toBe("x1\nx2\nb3\nxa4");
});

test("gR is replace mode", () => {
  const [buf, vim] = setup("abc");
  keys(vim, buf, "gRxy<Esc>");
  expect(buf.text()).toBe("xyc");
});

test("keystrokes on a long note stay fast", () => {
  let text = "";
  for (let i = 0; i < 10_000; i++) {
    text += `line ${String(i)} with some words (and a pair) here\n`;
  }
  const [buf, vim] = setup(text);
  keys(vim, buf, "5000G");
  const seq = parseKeys("jjwwbxdwuiab<Esc>ddpu<C-r>ci(z<Esc>.u>>Vjd/pair<CR>n*#yyp:s/line/LINE/<CR>u");
  const times: number[] = [];
  for (let r = 0; r < 5; r++) {
    for (const k of seq) {
      const t = performance.now();
      vim.feed(buf, k);
      times.push((performance.now() - t) * 1000);
    }
  }
  times.sort((a, b) => a - b);
  const p99 = times[Math.floor((times.length * 99) / 100)] ?? 0;
  console.log(`vim keys on 10 000 lines: p99 ${p99.toFixed(0)} µs`);
  expect(p99).toBeLessThan(50_000);
});

test("registers follow vim", () => {
  const r = new Registers(new MemoryClipboard());
  r.yank(null, register("abc", CHARWISE));
  expect(r.peek("0")?.text).toBe("abc");
  r.delete(null, register("x", CHARWISE), false, false);
  expect(r.peek("-")?.text).toBe("x");
  expect(r.peek('"')?.text).toBe("x");
  r.delete(null, register("l1\n", LINEWISE), true, false);
  r.delete(null, register("l2\n", LINEWISE), true, false);
  expect(r.peek("1")?.text).toBe("l2\n");
  expect(r.peek("2")?.text).toBe("l1\n");
  r.yank("a", register("A", CHARWISE));
  r.yank("A", register("B", CHARWISE));
  expect(r.peek("a")?.text).toBe("AB");
  r.delete("_", register("gone", CHARWISE), false, false);
  expect(r.peek('"')?.text).toBe("AB");
});

test("ex ranges, names and substitute args", () => {
  const c = parseEx("%s/a/b/g");
  expect(c.ok && c.data.range.t === "whole" && c.data.name === "s" && c.data.args === "/a/b/g").toBe(true);
  const d = parseEx(".,+2d");
  expect(d.ok ? d.data.range : null).toEqual({ t: "two", a: { base: { t: "current" }, offset: 0 }, b: { base: null, offset: 2 }, semi: false });
  const e = parseEx("sg");
  expect(e.ok ? [e.data.name, e.data.args] : null).toEqual(["s", "g"]);
  const s = parseSubstitute("/a\\/b/c&/gi 3");
  expect([s.pattern, s.replacement, s.global, s.ignoreCase, s.count]).toEqual(["a/b", "c&", true, true, 3]);
});

test("vim magic translates to regex", () => {
  expect(translate("foo\\(bar\\)\\+")[0]).toBe("foo(bar)+");
  expect(translate("\\<word\\>")[0]).toBe("\\bword\\b");
  expect(translate("x\\{-1,}")[0]).toBe("x{1,}?");
  expect(translate("\\v(a|b)+")[0]).toBe("(a|b)+");
  expect(translate("^\\s*\\d$")[0]).toBe("^[ \\t]*[0-9]$");
  expect(translate("Foo\\c")[1]).toBe(true);
  expect(compile("Foo", true, true, true)?.regex.test("foo")).toBe(false);
  expect(expandReplacement("[&]\\2\\1\\u\\0x\\Uyz\\E!", ["ab", "a", "b"])).toBe("[ab]baAbxYZ!");
});

test("numbers", () => {
  expect(findNumber(Array.from("x 0x0f y"), 0)).toEqual([2, 6, "0x0f"]);
  expect(addToNumber("0x0f", 1)).toBe("0x10");
  expect(addToNumber("0xFF", 1)).toBe("0x100");
  expect(addToNumber("007", 1)).toBe("008");
  expect(addToNumber("-1", 2)).toBe("1");
  expect(addToNumber("9", -10)).toBe("-1");
  expect(findNumber(Array.from("abc-5"), 0)).toEqual([3, 5, "-5"]);
  expect(findNumber(Array.from("none"), 0)).toBeNull();
});
