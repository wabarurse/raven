import { expect, test } from "bun:test";
import type { Probe } from "../../src/app/attach/probe";
import { answersFrom, AUTO, cached, decide, DEFAULT_CELL, defaultProbe, modeName, modeNamed, nextMode, readEnv, throughTmux, withCached, asks, type Env } from "../../src/app/attach/probe";

function env(pairs: [string, string][]): Env {
  return readEnv((name) => pairs.find(([k]) => k === name)?.[1] ?? null);
}

const caps = (kitty: boolean, sixel: boolean, sized = false) => ({ kittyGraphics: kitty, sixel, scaledText: sized, explicitWidth: sized });

test("kitty answers its query and reports the cell", () => {
  const a = answersFrom(caps(true, false), [800, 480], [80, 24]);
  expect(a.cell).toEqual([10, 20]);
  expect(decide(a, env([]))).toEqual({ graphics: "kitty", cell: [10, 20], textSizing: false });
  expect(decide(a, env([["TERM_PROGRAM", "WezTerm"]])).graphics).toBe("iterm2");
});

test("a terminal that reads sixel gets sixel", () => {
  expect(decide(answersFrom(caps(false, true), null, [80, 24]), env([]))).toEqual({ graphics: "sixel", cell: DEFAULT_CELL, textSizing: false });
});

test("iterm2 is known by its name and wins over its sixel", () => {
  const a = answersFrom(caps(false, true), [1200, 816], [80, 24]);
  expect(decide(a, env([["TERM_PROGRAM", "iTerm.app"]]))).toEqual({ graphics: "iterm2", cell: [15, 34], textSizing: false });
  expect(decide(answersFrom(caps(false, false), null, [80, 24]), env([["LC_TERMINAL", "iTerm2"]])).graphics).toBe("iterm2");
});

test("a silent terminal gets half blocks", () => {
  expect(decide(answersFrom(caps(false, false), null, [80, 24]), env([["TERM", "xterm-256color"]]))).toEqual(defaultProbe());
});

test("the terminal is named from its environment", () => {
  expect(env([["TERM", "xterm-kitty"]]).id).toBe("xterm-kitty");
  expect(env([["TERM", "xterm-256color"], ["TERM_PROGRAM", "iTerm.app"]]).id).toBe("iTerm.app/xterm-256color");
  const inside = env([["TERM", "tmux-256color"], ["TMUX", "/tmp/tmux-1/default,1,0"]]);
  expect(inside.tmux && !inside.passthrough && !asks(inside)).toBe(true);
  expect(inside.id).toBe("tmux-256color/tmux");
  expect(throughTmux(inside, [10, 20])).toBeNull();
  expect(env([]).id).toBe("unknown");
});

test("inside tmux with passthrough the outer terminal is read from its environment", () => {
  const ghostty = env([["TERM", "tmux-256color"], ["TMUX", "/tmp/tmux-1/default,1,0"], ["GHOSTTY_RESOURCES_DIR", "/Applications/Ghostty.app/Contents/Resources/ghostty"], ["RAVEN_TUI_TMUX_PASSTHROUGH", "1"]]);
  expect(ghostty.passthrough && !asks(ghostty)).toBe(true);
  expect(throughTmux(ghostty, [10, 20])).toEqual({ graphics: "kitty", cell: [10, 20], textSizing: false });
  const iterm = env([["TERM", "screen-256color"], ["TMUX", "/tmp/tmux-1/default,1,0"], ["LC_TERMINAL", "iTerm2"], ["RAVEN_TUI_TMUX_PASSTHROUGH", "1"]]);
  expect(throughTmux(iterm, [9, 18])?.graphics).toBe("iterm2");
  expect(throughTmux(env([["TERM", "tmux-256color"], ["TMUX", "x"], ["RAVEN_TUI_TMUX_PASSTHROUGH", "1"]]), [10, 20])).toBeNull();
  expect(env([["TMUX", "x"], ["RAVEN_TUI_TMUX_PASSTHROUGH", "0"]]).passthrough).toBe(false);
  expect(env([["RAVEN_TUI_TMUX_PASSTHROUGH", "1"]]).passthrough).toBe(false);
});

test("the answer is kept per terminal", () => {
  const probe: Probe = { graphics: "sixel", cell: [9, 18], textSizing: false };
  const cache = withCached(null, "foot", probe);
  expect(cached(cache, "foot")).toEqual(probe);
  expect(cached(cache, "xterm-kitty")).toBeNull();
  const both = withCached(cache, "xterm-kitty", { graphics: "kitty", cell: [10, 20], textSizing: false });
  expect(cached(both, "foot")).toEqual(probe);
  expect(cached(both, "xterm-kitty")?.graphics).toBe("kitty");
  expect(cached({ foot: { protocol: "pixels" } }, "foot")).toBeNull();
  expect(cached(null, "foot")).toBeNull();
});

test("the mode cycles through every choice", () => {
  let mode = AUTO;
  const names: string[] = [];
  for (let i = 0; i < 6; i++) {
    names.push(modeName(mode));
    expect(modeNamed(modeName(mode))).toEqual(mode);
    mode = nextMode(mode);
  }
  expect(names).toEqual(["auto", "off", "halfblocks", "kitty", "iterm2", "sixel"]);
  expect(mode).toEqual(AUTO);
  expect(modeNamed("pixels")).toBeNull();
});

test("a terminal that sizes text is remembered with its answer", () => {
  expect(decide(answersFrom(caps(true, false, true), null, [80, 24]), env([])).textSizing).toBe(true);
  expect(answersFrom(caps(true, false, false), null, [80, 24]).textSizing).toBe(false);
  const probe: Probe = { graphics: "kitty", cell: [10, 20], textSizing: true };
  expect(cached(withCached(null, "kitty", probe), "kitty")).toEqual(probe);
  expect(cached({ kitty: { protocol: "kitty", cell: [10, 20] } }, "kitty")).toBeNull();
});
