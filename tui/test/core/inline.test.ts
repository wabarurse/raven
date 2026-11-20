import { expect, test } from "bun:test";
import { F, checkboxRange, faceHas, glyphText, listPrefixLen, plainFace, quotePrefixLen, spans, spansAndLinks, type Face } from "../../src/core/editor/inline";
import type { LineKind } from "../../src/core/editor/scan";
import { setIconSet } from "../../src/core/icons";

const P: LineKind = { t: "paragraph" };

function rendered(text: string, kind: LineKind): string {
  const cs = Array.from(text);
  return spans(text, kind, 1, false)
    .map((s) => (s.role.t === "mark" ? "" : s.role.t === "glyph" ? glyphText(s.role.glyph) : cs.slice(s.start, s.end).join("")))
    .join("");
}

function faceAt(text: string, kind: LineKind, needle: string): Face {
  const at = Array.from(text.slice(0, text.indexOf(needle))).length;
  return spans(text, kind, 1, false).find((s) => s.start <= at && at < s.end)?.face ?? plainFace();
}

test("tags take their colours where strata-editor finds them", () => {
  const line = "plan #project/raven-tui, not a&#x27; or word#tag, `#code` and [#link](https://a.b)";
  expect(faceHas(faceAt(line, P, "#project/raven-tui"), F.TAG)).toBe(true);
  expect(faceHas(faceAt(line, P, "x27"), F.TAG)).toBe(false);
  expect(faceHas(faceAt(line, P, "tag,"), F.TAG)).toBe(false);
  expect(faceHas(faceAt(line, P, "code"), F.TAG)).toBe(false);
  expect(faceHas(faceAt(line, P, "link"), F.TAG)).toBe(false);
  expect(faceHas(faceAt("# heading", { t: "heading", level: 1 }, "heading"), F.TAG)).toBe(false);
  expect(faceHas(faceAt("## heading #tagged", { t: "heading", level: 2 }, "#tagged"), F.TAG)).toBe(true);
  expect(rendered("a #tag stays written", P)).toBe("a #tag stays written");
});

test("footnotes show their id alone", () => {
  expect(rendered("a claim[^1] and another[^note-2].", P)).toBe("a claim1 and anothernote-2.");
  expect(faceHas(faceAt("a claim[^1] here", P, "1"), F.FOOTNOTE)).toBe(true);
  expect(rendered("[^1]: the source", P)).toBe("1: the source");
  expect(faceHas(faceAt("[^1]: the source", P, "source"), F.FOOTNOTE)).toBe(false);
  expect(rendered("`[^1]` stays code, [^] is nothing", P)).toBe("[^1] stays code, [^] is nothing");
});

test("a callout's first line is its icon and title", () => {
  const q: LineKind = { t: "quote" };
  expect(rendered("> [!info]", q)).toBe("\u{f05a} Info");
  expect(rendered("> [!WARNING]- careful now", q)).toBe("\u{f071} careful now");
  expect(rendered("> [!tip] a **bold** tip", q)).toBe("\u{f0eb} a bold tip");
  expect(rendered("> [!custom] own words", q)).toBe("\u{f05a} own words");
  const face = faceAt("> [!danger] hot", q, "hot");
  expect(faceHas(face, F.CALLOUT)).toBe(true);
  expect(face.color).toEqual([0xd0, 0x88, 0x88]);
  expect(faceAt("> [!custom] own", q, "own").color).toBeNull();
  expect(rendered("> the body", q)).toBe("▎ the body");
  expect(rendered("> see [!info] later", q)).toBe("▎ see [!info] later");
  expect(rendered(">[!note]", q)).toBe("\u{f044} Note");
  setIconSet("ascii");
  expect(rendered("> [!info]", q)).toBe("i Info");
  expect(rendered("> [!WARNING]- careful now", q)).toBe("! careful now");
  setIconSet("nerd");
});

test("emphasis hides its markers and styles the text", () => {
  expect(rendered("a **bold** and *it* and ~~gone~~ and `code`", P)).toBe("a bold and it and gone and code");
  const line = "a **bold** and *it* and ~~gone~~ and `code` and ***both***";
  expect(faceHas(faceAt(line, P, "bold"), F.BOLD)).toBe(true);
  expect(faceHas(faceAt(line, P, "it"), F.ITALIC)).toBe(true);
  expect(faceHas(faceAt(line, P, "gone"), F.STRIKE)).toBe(true);
  expect(faceHas(faceAt(line, P, "code"), F.CODE)).toBe(true);
  const both = faceAt(line, P, "both");
  expect(faceHas(both, F.BOLD) && faceHas(both, F.ITALIC)).toBe(true);
  expect(faceAt(line, P, "and")).toEqual(plainFace());
  expect(rendered("__bold__ _it_ snake_case_word 2*3*4", P)).toBe("bold it snake_case_word 234");
});

test("unbalanced or escaped markers stay text", () => {
  expect(rendered("a * b ** c", P)).toBe("a * b ** c");
  expect(rendered("\\*not it\\* and \\\\ and a\\b", P)).toBe("*not it* and \\ and a\\b");
  expect(rendered("`**code**` stays", P)).toBe("**code** stays");
  expect(rendered("``a ` b``", P)).toBe("a ` b");
});

test("links show their text", () => {
  expect(rendered("see [the docs](https://x.y/z) now", P)).toBe("see the docs now");
  expect(rendered("[[Target]] and [[Target|shown]] and [[a_b_c]]", P)).toBe("Target and shown and a_b_c");
  expect(rendered("<https://x.y> [**b**](u)", P)).toBe("https://x.y b");
  expect(faceHas(faceAt("see [the docs](https://x.y/z)", P, "docs"), F.LINK)).toBe(true);
  expect(faceHas(faceAt("[[Target|shown]]", P, "shown"), F.LINK)).toBe(true);
  expect(rendered("[ref] [a][b]", P)).toBe("[ref] [a][b]");
});

test("an embed shows as a card with its label", () => {
  expect(rendered("![alt](pic.png) after", P)).toBe("\u{f1c5} alt after");
  expect(rendered("![cat|640](http://h/api/files/f1/content)", P)).toBe("\u{f1c5} cat");
  expect(rendered('![\u{1f4c4} report.pdf|640x400](u "open:u")', P)).toBe("\u{f1c1} report.pdf");
  expect(rendered('![clip](v.mp4 "video")', P)).toBe("\u{f1c8} clip");
  expect(rendered("![a|b](u)", P)).toBe("\u{f1c5} a|b");
  setIconSet("ascii");
  expect(rendered('![\u{1f4c4} report.pdf](u "open:u")', P)).toBe("= report.pdf");
  expect(rendered("![alt](pic.png)", P)).toBe("# alt");
  setIconSet("nerd");
  expect(faceHas(faceAt("![alt](pic.png)", P, "alt"), F.LINK)).toBe(true);
  expect(rendered("![alt][ref]", P)).toBe("![alt][ref]");
});

test("bare web addresses are links as GFM finds them", () => {
  const found = (text: string): Array<[string, string]> => {
    const cs = Array.from(text);
    return spansAndLinks(text, P, 0, false)[1]
      .filter((l) => l.text[0] === l.start && l.text[1] === l.end)
      .map((l): [string, string] => [cs.slice(l.start, l.end).join(""), l.target]);
  };
  const same = (text: string, address: string): void => {
    expect(found(text)).toEqual([[address, address]]);
  };
  same("see https://example.com/x", "https://example.com/x");
  same("(https://example.com/a_(b)) and", "https://example.com/a_(b)");
  same("go to http://a.b/c?d=1, then", "http://a.b/c?d=1");
  same("is it https://x.y/z?", "https://x.y/z");
  same("https://x.y/z&amp; more", "https://x.y/z");
  same("**https://x.y/z**", "https://x.y/z");
  expect(found("at www.example.com.")).toEqual([["www.example.com", "https://www.example.com"]]);
  for (const text of [
    "xhttps://example.com",
    "http://localhost/x",
    "http://a_b.c_d/x",
    "`https://example.com`",
    "[text](https://example.com/x)",
    "<https://example.com/x>",
    "[[https://example.com/x]]",
  ]) {
    expect(found(text)).toEqual([]);
  }
  expect(rendered("see https://x.y/z now", P)).toBe("see https://x.y/z now");
});

test("highlight and comment are raven's own", () => {
  expect(rendered("a ==marked== b %%hidden%% c", P)).toBe("a marked b  c");
  expect(faceHas(faceAt("a ==marked== b", P, "marked"), F.HIGHLIGHT)).toBe(true);
  expect(rendered("==a=b== ==**both**== =x= ====", P)).toBe("a=b both =x= ====");
  expect(rendered("`==code==` and `%%code%%`", P)).toBe("==code== and %%code%%");
  expect(rendered("keep %%dropped", P)).toBe("keep ");
  const text = "still hidden %% shown";
  const cs = Array.from(text);
  const open = spans(text, P, 0, true)
    .filter((s) => s.role.t === "text")
    .map((s) => cs.slice(s.start, s.end).join(""))
    .join("");
  expect(open).toBe(" shown");
});

test("block prefixes become glyphs or hide", () => {
  expect(rendered("## Title with *it*", { t: "heading", level: 2 })).toBe("Title with it");
  expect(faceAt("## Title", { t: "heading", level: 2 }, "Title").heading).toBe(2);
  const item: LineKind = { t: "listItem", indent: 0, ordered: false };
  expect(rendered("- item", item)).toBe("• item");
  expect(rendered("    * item", { t: "listItem", indent: 4, ordered: false })).toBe("    • item");
  expect(rendered("12. item", { t: "listItem", indent: 0, ordered: true })).toBe("12. item");
  expect(rendered("- [ ] todo", { t: "task", indent: 0, checked: false })).toBe("☐ todo");
  expect(rendered("- [x] done", { t: "task", indent: 0, checked: true })).toBe("☑ done");
  expect(rendered("  1. [x] done", { t: "task", indent: 2, checked: true })).toBe("  1. ☑ done");
  expect(faceHas(faceAt("- [x] done", { t: "task", indent: 0, checked: true }, "done"), F.DONE)).toBe(true);
  expect(rendered("> quoted **text**", { t: "quote" })).toBe("▎ quoted text");
  expect(rendered("> > nested", { t: "quote" })).toBe("▎ ▎ nested");
  expect(rendered("> - [x] in a quote", { t: "quote" })).toBe("▎ ☑ in a quote");
  expect(rendered("> - item in a quote", { t: "quote" })).toBe("▎ • item in a quote");
  expect(rendered("---", { t: "rule" })).toBe("─");
  expect(rendered("```rust", { t: "fenceOpen" })).toBe("");
  expect(rendered("# not *parsed*", { t: "fenceBody" })).toBe("# not *parsed*");
});

test("bullets are hollow at every second depth", () => {
  const item: LineKind = { t: "listItem", indent: 0, ordered: false };
  const g = (depth: number): unknown => spans("- x", item, depth, false)[0]?.role;
  expect(g(1)).toEqual({ t: "glyph", glyph: { t: "bullet", hollow: false } });
  expect(g(2)).toEqual({ t: "glyph", glyph: { t: "bullet", hollow: true } });
  expect(g(3)).toEqual({ t: "glyph", glyph: { t: "bullet", hollow: false } });
  expect(g(4)).toEqual({ t: "glyph", glyph: { t: "bullet", hollow: true } });
});

test("spans cover the line exactly once whatever it holds", () => {
  const lines = [
    "plain",
    "日本語 **太字** と `コード` と [[リンク|別名]]",
    "    indented *text* is not a code block",
    "# heading ==with== %%all%% **of** it",
    "- [x] task with [link](u) and \\* escape",
    "> quote with ~~strike~~ and $x^2$ math",
    "| a | **b** |",
    "e\u{301} *x* 👍🏽 **y**",
    "***",
    "*",
    "[",
    "%%",
    "====",
  ];
  const kinds: LineKind[] = [
    P,
    { t: "heading", level: 1 },
    { t: "listItem", indent: 0, ordered: false },
    { t: "task", indent: 0, checked: true },
    { t: "quote" },
    { t: "tableRow" },
    { t: "fenceOpen" },
    { t: "rule" },
  ];
  for (const line of lines) {
    for (const kind of kinds) {
      for (const inComment of [false, true]) {
        let at = 0;
        for (const s of spans(line, kind, 2, inComment)) {
          expect(s.start).toBe(at);
          expect(s.end).toBeGreaterThan(s.start);
          at = s.end;
        }
        expect(at).toBe(Array.from(line).length);
      }
    }
  }
});

test("quote prefix and checkbox range", () => {
  expect(quotePrefixLen("> text")).toBe(2);
  expect(quotePrefixLen(">text")).toBe(1);
  expect(quotePrefixLen("> > deep")).toBe(4);
  expect(quotePrefixLen(">")).toBe(0);
  expect(quotePrefixLen("plain")).toBe(0);
  expect(quotePrefixLen("> - [ ] task")).toBe(8);
  expect(checkboxRange("> - [x] task")).toEqual([4, 7]);
  expect(checkboxRange("- [ ] a")).toEqual([2, 5]);
  expect(checkboxRange("  1. [x]")).toEqual([5, 8]);
  expect(checkboxRange("- [ ]a")).toBeNull();
  expect(checkboxRange("[ ] a")).toBeNull();
});

test("the hanging indent prefix is the TypeScript's", () => {
  const table: Array<[string, number]> = [
    ["- item", 2],
    ["  - nested", 4],
    ["  - [ ] task", 8],
    ["1. ordered", 3],
    ["12) x", 4],
    ["- ", 0],
    ["-", 0],
    ["plain", 0],
    ["- [ ]", 2],
    ["- [x]  done", 7],
    ["\t* tab", 3],
    ["-  two spaces", 3],
    ["1234567890. x", 0],
  ];
  for (const [line, len] of table) {
    expect(`${line}:${String(listPrefixLen(line))}`).toBe(`${line}:${String(len)}`);
  }
});
