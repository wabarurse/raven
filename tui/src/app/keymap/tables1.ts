import type { Action } from "../../core/editor/types";
import { alt, char, ctrl, named, shift } from "./chord";
import { bind, command, edit, normal, type Binding, type BindingOptions, type Legacy, type Target } from "./types";

const c = char;
const k = named;
const cmd = command;

export const GLOBAL: readonly Binding[] = [
  bind("popup", k("up"), cmd("popup.up")),
  bind("popup", k("down"), cmd("popup.down")),
  bind("popup", ctrl("p"), cmd("popup.up")),
  bind("popup", ctrl("n"), cmd("popup.down")),
  bind("popup", k("pageUp"), cmd("popup.page_up")),
  bind("popup", k("pageDown"), cmd("popup.page_down")),
  bind("popup", k("enter"), cmd("popup.accept")),
  bind("popup", k("esc"), cmd("popup.close")),
  bind("commandRow", k("enter"), cmd("row.accept")),
  bind("commandRow", k("esc"), cmd("row.cancel")),
  bind("commandRow", ctrl("c"), cmd("row.cancel")),
  bind("commandRow", k("backspace"), cmd("row.erase")),
  bind("commandRow", k("up"), cmd("row.older")),
  bind("commandRow", k("down"), cmd("row.newer")),
  bind("commandRow", k("tab"), cmd("row.complete")),
  bind("commandRow", ctrl("u"), cmd("row.clear")),
  bind("commandRow", alt(k("backspace")), cmd("row.erase_word")),
  bind("commandRow", ctrl("w"), cmd("row.erase_word")),
];

const zz = { after: c("z") };

export const LIST: readonly Binding[] = [
  normal("list", c("j"), cmd("list.down")),
  normal("list", k("down"), cmd("list.down")),
  normal("list", c("k"), cmd("list.up")),
  normal("list", k("up"), cmd("list.up")),
  normal("list", c("g"), cmd("list.first"), { after: c("g") }),
  normal("list", k("home"), cmd("list.first")),
  normal("list", c("G"), cmd("list.last")),
  normal("list", k("end"), cmd("list.last")),
  normal("list", ctrl("d"), cmd("list.half_down")),
  normal("list", ctrl("u"), cmd("list.half_up")),
  normal("list", ctrl("f"), cmd("list.page_down")),
  normal("list", k("pageDown"), cmd("list.page_down")),
  normal("list", ctrl("b"), cmd("list.page_up")),
  normal("list", k("pageUp"), cmd("list.page_up")),
  normal("list", c("z"), cmd("list.scroll_center"), zz),
  normal("list", c("t"), cmd("list.scroll_top"), zz),
  normal("list", c("b"), cmd("list.scroll_bottom"), zz),
  normal("list", c("a"), cmd("list.fold_toggle"), zz),
  normal("list", c("c"), cmd("list.fold_close"), zz),
  normal("list", c("o"), cmd("list.fold_open"), zz),
  normal("list", c("M"), cmd("list.fold_all"), zz),
  normal("list", c("R"), cmd("list.unfold_all"), zz),
  normal("list", k("enter"), cmd("list.open")),
  normal("list", c(" "), cmd("hnote.quick_look_row")),
  normal("list", c("l"), cmd("list.open")),
  normal("list", k("right"), cmd("list.open")),
  normal("list", k("tab"), cmd("list.toggle")),
  normal("list", c("/"), cmd("row.search")),
  normal("list", c("n"), cmd("list.next_hit")),
  normal("list", c("N"), cmd("list.previous_hit")),
  normal("list", c("A"), cmd("note.new")),
  normal("list", c("d"), cmd("list.trash"), { after: c("d") }),
  normal("list", c("u"), cmd("list.undo_trash")),
  normal("list", c("y"), cmd("list.copy_link"), { after: c("y") }),
  normal("list", c("b"), cmd("list.bookmark")),
  normal("list", c("M"), cmd("graph.open")),
  normal("list", c("S"), cmd("note.share")),
  normal("list", c(":"), cmd("row.command")),
  normal("list", c("q"), cmd("list.quit")),
  normal("list", c("Z"), cmd("list.quit"), { after: c("Z") }),
  normal("list", k("esc"), cmd("list.clear")),
  normal("list", c("?"), cmd("help.open")),
];

function ins(chord: ReturnType<typeof char>, target: Target, options: BindingOptions = {}): Binding {
  return bind("editor", chord, target, { mode: "insert", ...options });
}

function vis(chord: ReturnType<typeof char>, target: Target, options: BindingOptions = {}): Binding {
  return bind("editor", chord, target, { mode: "visual", ...options });
}

const fmt = (format: "bold" | "italic" | "link" | "highlight" | "comment"): Target => edit({ t: "format", format });
const task: Action = { t: "toggleTask" };
const altI: Legacy = { t: "chord", chord: alt(c("i")) };

function formatRows(row: typeof ins): Binding[] {
  return [
    row(ctrl("b"), fmt("bold"), { desktop: "⌘B" }),
    row(ctrl("i"), fmt("italic"), { legacy: altI, desktop: "⌘I" }),
    row(ctrl("k"), fmt("link"), { desktop: "⌘K" }),
    row(shift(ctrl("h")), fmt("highlight"), { legacy: { t: "chord", chord: alt(c("h")) }, desktop: "⌘⇧H" }),
    row(ctrl("/"), fmt("comment"), { desktop: "⌘/" }),
    row(ctrl("l"), edit(task), { desktop: "⌘L" }),
  ];
}

export const EDITOR: readonly Binding[] = [
  ...formatRows(ins),
  ins(ctrl("y"), cmd("editor.redo"), { desktop: "⌘⇧Z" }),
  ins(shift(ctrl("z")), cmd("editor.redo"), { legacy: { t: "unreachable" }, desktop: "⌘⇧Z" }),
  ...formatRows(vis),
  normal("editor", ctrl("r"), cmd("editor.redo")),
  normal("editor", shift(ctrl("z")), cmd("editor.redo"), { legacy: { t: "unreachable" }, desktop: "⌘⇧Z" }),
];
