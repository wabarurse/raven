import type { Action } from "../../core/editor/types";
import { allEx } from "../commands/ex";
import { findCommand } from "../commands/registry";
import { bindings } from "../keymap";
import type { Chord } from "../keymap/chord";
import type { Context } from "../keymap/types";
import { GRAPH, HNOTE, LIST, NOTE, type ScreenId } from "../screens/ids";

export function pageName(page: ScreenId): string {
  if (page === LIST) {
    return "list";
  }
  if (page === NOTE) {
    return "editor";
  }
  if (page === GRAPH) {
    return "graph";
  }
  return page === HNOTE ? "hnote" : "viewer";
}

const NAMED: Record<string, string> = {
  left: "←",
  right: "→",
  up: "↑",
  down: "↓",
  enter: "enter",
  esc: "esc",
  tab: "tab",
  backTab: "shift-tab",
  backspace: "backspace",
  delete: "delete",
  home: "home",
  end: "end",
  pageUp: "pgup",
  pageDown: "pgdn",
  insert: "insert",
  null: "null",
};

export function chordLabel(chord: Chord): string {
  let out = "";
  if (chord.ctrl) {
    out += "ctrl-";
  }
  if (chord.alt) {
    out += "alt-";
  }
  if (chord.shift) {
    out += "shift-";
  }
  const c = chord.code;
  if (c.t === "char") {
    out += c.c === " " ? "space" : c.c;
  } else if (c.t === "f") {
    out += `f${c.n}`;
  } else {
    out += NAMED[c.t] ?? c.t;
  }
  return out;
}

export function keyOf(command: string): string | null {
  const row = bindings().find((r) => r.target.t === "command" && r.target.id === command);
  return row === undefined ? null : chordLabel(row.chord);
}

function describe(action: Action): string | null {
  switch (action.t) {
    case "format":
      return `format: ${action.format.toLowerCase()}`;
    case "undo":
    case "redo":
    case "copy":
    case "cut":
      return action.t;
    case "selectAll":
      return "select the whole note";
    case "toggleTask":
      return "toggle a task checkbox";
    case "indent":
      return "nest a list item";
    case "outdent":
      return "un-nest a list item";
    default:
      return null;
  }
}

function sections(page: ScreenId): [Context, string][] {
  let out: [Context, string][];
  if (page === LIST) {
    out = [["list", "list (normal mode)"]];
  } else if (page === NOTE) {
    out = [
      ["editor", "editor (vim): insert and visual chords"],
      ["title", "note title"],
      ["completion", "link completion"],
      ["refine", "refine bar"],
      ["prompt", "export path"],
      ["dialog", "attachment dialogs"],
    ];
  } else if (page === GRAPH) {
    out = [["graph", "graph (view only)"]];
  } else if (page === HNOTE) {
    out = [["hnote", "hnote pages"]];
  } else {
    out = [["viewer", "attachment viewer"]];
  }
  out.push(["global", "every page"], ["popup", "search popup"], ["commandRow", "command row"]);
  return out;
}

export type HelpLine = { t: "heading"; title: string } | { t: "keys"; keys: string; does: string } | { t: "blank" };

const KITTY_ONLY = "†";

const VIM_KEYS: [string, [string, string][]][] = [
  [
    "raven commands (shift+key)",
    [
      ["R", "refine the note (visual: the selection)"],
      ["S", "share: public / private, open in browser, export pdf (vim's S is cc)"],
      ["K", "peek at the linked note"],
      ["Q  -", "back to the page the editor came from"],
      ["gR", "vim's replace mode"],
      ["gd  ⏎", "follow the link (⏎ on an embed opens it)"],
      ["gr", "notes linking here"],
      ["gx", "open the web address"],
      ["ctrl-l", "tick the task box"],
      ["ctrl-^", "the previous note"],
    ],
  ],
  [
    "undo",
    [
      ["u  ctrl-z", "undo (one command, one insert, one refine)"],
      ["ctrl-r  ctrl-y (insert)", "redo"],
      [":q!  ZQ", "back, undoing this visit's changes"],
    ],
  ],
  [
    "vim",
    [
      ["i a I A o O", "insert"],
      ["v V ctrl-v", "visual: char, line, block"],
      ["h j k l w b e", "move; counts work"],
      ["j k ↓ ↑  gj gk", "by screen row in wrapped text; 5j dj by line"],
      ["d c y > < p", "operators, with motions and text objects"],
      ["il al i* ic", "markdown objects: link, emphasis, code"],
      [". q{a} @{a}", "repeat, record, play"],
      ["/ ? n N * #", "search"],
      ["m{a} '{a}", "marks"],
      ["ctrl-o ctrl-i", "jump back / forward, across notes"],
      ["za zo zc zR zM", "folds"],
      [": ZZ", "commands; back"],
    ],
  ],
];

const TERMINAL_KEYS: [string, string][] = [
  ["†", "only with the kitty keyboard protocol"],
  ["⌘-key", "as ctrl-key where the terminal passes it"],
  ["ctrl-y", "redo in every terminal, apple's included"],
];

function exLines(): HelpLine[] {
  return allEx().map((spec): HelpLine => ({ t: "keys", keys: `:${spec.name}`, does: spec.title }));
}

export function lines(page: ScreenId): HelpLine[] {
  const out: HelpLine[] = [];
  for (const [context, title] of sections(page)) {
    const rows: [string, string][] = [];
    for (const row of bindings().filter((r) => r.context === context)) {
      const does = row.target.t === "command" ? (findCommand(row.target.id)?.title ?? null) : describe(row.target.action);
      if (does === null) {
        continue;
      }
      let keys = row.after === null ? chordLabel(row.chord) : `${chordLabel(row.after)}${chordLabel(row.chord)}`;
      if (row.legacy.t === "chord") {
        keys = `${keys} (${chordLabel(row.legacy.chord)})`;
      } else if (row.legacy.t === "unreachable") {
        keys += KITTY_ONLY;
      }
      const joined = rows.find(([, other]) => other === does);
      if (joined !== undefined) {
        joined[0] += `, ${keys}`;
      } else {
        rows.push([keys, does]);
      }
    }
    if (rows.length === 0) {
      continue;
    }
    if (out.length > 0) {
      out.push({ t: "blank" });
    }
    out.push({ t: "heading", title });
    out.push(...rows.map(([keys, does]): HelpLine => ({ t: "keys", keys, does })));
    if (context === "list") {
      out.push({ t: "blank" }, { t: "heading", title: "commands (:)" }, ...exLines(), { t: "keys", keys: ":{n}", does: "row n" });
    }
    if (context === "editor") {
      for (const [heading, keys] of VIM_KEYS) {
        out.push({ t: "blank" }, { t: "heading", title: heading }, ...keys.map(([k, d]): HelpLine => ({ t: "keys", keys: k, does: d })));
      }
      out.push({ t: "blank" }, { t: "heading", title: "commands (:)" }, ...exLines());
      out.push({ t: "blank" }, { t: "heading", title: "terminal keys" }, ...TERMINAL_KEYS.map(([k, d]): HelpLine => ({ t: "keys", keys: k, does: d })));
    }
  }
  return out;
}
