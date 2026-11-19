import { describe, expect, test } from "bun:test";
import type { Action } from "../../src/core/editor/types";
import { charKey, namedKey } from "../../src/app/keys";
import { alt, char, ctrl, named, resolve, resolveIn, shift, targetEq, toEvent, type Chord, type Context, type KeyMode, type Target } from "../../src/app/keymap";
import { targetSeq } from "../kit/keymap";

function editorTarget(mode: KeyMode, chord: Chord): Target | null {
  return targetSeq("editor", mode, null, chord);
}

function isEdit(t: Target | null, action: Action): boolean {
  return t !== null && targetEq(t, { t: "edit", action });
}

function isCmd(t: Target | null, id: string): boolean {
  return t !== null && t.t === "command" && t.id === id;
}

function command(context: Context, chord: Chord): string | null {
  const row = resolve([context, "global"], toEvent(chord));
  return row !== null && row.target.t === "command" ? row.target.id : null;
}

describe("keymap modes", () => {
  test("the editor is vim with the desktop chords in insert and visual mode", () => {
    const rows: [string, Action][] = [
      ["b", { t: "format", format: "bold" }],
      ["k", { t: "format", format: "link" }],
      ["/", { t: "format", format: "comment" }],
      ["l", { t: "toggleTask" }],
    ];
    for (const [key, action] of rows) {
      expect(isEdit(editorTarget("insert", ctrl(key)), action)).toBe(true);
    }
    expect(isEdit(editorTarget("visual", ctrl("b")), { t: "format", format: "bold" })).toBe(true);
    expect(isCmd(editorTarget("normal", ctrl("r")), "editor.redo")).toBe(true);
    expect(isCmd(editorTarget("insert", ctrl("y")), "editor.redo")).toBe(true);
    expect(isCmd(editorTarget("normal", shift(ctrl("z"))), "editor.redo")).toBe(true);
    expect(editorTarget("normal", ctrl("z"))).toBeNull();
    expect(editorTarget("normal", char("u"))).toBeNull();
    expect(editorTarget("insert", ctrl("r"))).toBeNull();
    expect(editorTarget("normal", ctrl("b"))).toBeNull();
    expect(editorTarget("normal", named("esc"))).toBeNull();
    expect(editorTarget("normal", alt(char("x")))).toBeNull();
    for (const key of ["q", "n", "w", "o", "e", "\\", "j", "k"]) {
      expect(targetSeq("list", "normal", null, ctrl(key))).toBeNull();
    }
  });

  test("option space is no search on any page", () => {
    const keys = [charKey(" ", { alt: true }), charKey("\u00a0")];
    const pages: Context[] = ["list", "editor", "graph", "hnote", "viewer"];
    for (const context of pages) {
      for (const key of keys) {
        const r = resolveIn([context, "global"], "normal", null, key);
        if (r.t === "row") {
          expect(isCmd(r.row.target, "search.open")).toBe(false);
        }
      }
    }
  });

  test("what terminals actually send is understood", () => {
    const redo = charKey("Z", { ctrl: true, shift: true });
    const r1 = resolveIn(["editor", "global"], "insert", null, redo);
    expect(r1.t === "row" && isCmd(r1.row.target, "editor.redo")).toBe(true);
    expect(resolveIn(["editor", "global"], "normal", null, charKey("Q", { shift: true })).t).toBe("none");
    const r2 = resolveIn(["list", "global"], "normal", null, charKey("G", { shift: true }));
    expect(r2.t === "row" && isCmd(r2.row.target, "list.last")).toBe(true);
    expect(resolveIn(["list", "global"], "normal", null, charKey("g")).t).toBe("pending");
    const r3 = resolveIn(["list", "global"], "normal", char("g"), charKey("g"));
    expect(r3.t === "row" && isCmd(r3.row.target, "list.first")).toBe(true);
    expect(resolveIn(["list", "global"], "normal", char("g"), charKey("x")).t).toBe("none");
    expect(namedKey("backTab", { shift: true }).code.t).toBe("backTab");
  });

  test("the embed under the caret has its keys", () => {
    expect(command("editor", alt(char("+")))).toBe("attachment.wider");
    expect(command("editor", alt(char("-")))).toBe("attachment.narrower");
    expect(command("editor", alt(char("o")))).toBe("attachment.open");
    expect(command("editor", alt(char("a")))).toBe("note.attach");
  });

  test("the viewer has the plans letters", () => {
    expect(command("viewer", char("o"))).toBe("viewer.open");
    expect(command("viewer", char("F"))).toBe("viewer.reveal");
    expect(command("viewer", char(" "))).toBe("viewer.quick_look");
    expect(command("viewer", char("q"))).toBe("viewer.close");
    expect(command("viewer", named("esc"))).toBe("viewer.close");
    expect(command("viewer", char("]"))).toBe("viewer.next_page");
    expect(command("viewer", char("0"))).toBe("viewer.fit_page");
    expect(command("viewer", char("w"))).toBe("viewer.fit_width");
    expect(command("dialog", char("c"))).toBeNull();
    expect(command("dialog", named("enter"))).toBe("dialog.accept");
  });
});
