import type { App } from "../app";
import { store, type Command } from "../event";
import { setMode } from "../screens/note";
import * as toast from "../shell/toast";

type ExRun = (app: App, args: string, bang: boolean) => Command[];

function edit(app: App, args: string): Command[] {
  const wanted = args.trim();
  if (wanted === "") {
    toast.error(app, ":e takes a note title");
    return [];
  }
  const lower = wanted.toLowerCase();
  const found =
    app.notes.find((n) => n.title.toLowerCase() === lower) ?? app.notes.find((n) => n.title.toLowerCase().startsWith(lower)) ?? app.notes.find((n) => n.title.toLowerCase().includes(lower));
  if (found !== undefined) {
    return app.openNote(found.id);
  }
  const commands = app.flushDraft();
  commands.push(store({ t: "createTitled", title: wanted }));
  return commands;
}

function setOption(app: App, option: string, commands: Command[]): void {
  switch (option) {
    case "raw":
      commands.push(...setMode(app, "source"));
      return;
    case "noraw":
      commands.push(...setMode(app, "live"));
      return;
    case "nu":
    case "number":
      app.vim.numbers = true;
      return;
    case "nonu":
    case "nonumber":
      app.vim.numbers = false;
      app.vim.relative = false;
      return;
    case "rnu":
    case "relativenumber":
      app.vim.numbers = true;
      app.vim.relative = true;
      return;
    case "nornu":
    case "norelativenumber":
      app.vim.relative = false;
      return;
    case "so?":
    case "scrolloff?":
      toast.info(app, `scrolloff=${app.vim.scrolloff}`);
      return;
    case "wrap":
      return;
    case "nowrap":
      toast.error(app, "nowrap is not available: notes always wrap");
      return;
  }
  if (option.startsWith("so=") || option.startsWith("scrolloff=")) {
    const value = option.slice(option.indexOf("=") + 1);
    const rows = /^[0-9]+$/.test(value) ? Number(value) : NaN;
    if (Number.isInteger(rows) && rows <= 65535) {
      app.vim.scrolloff = rows;
      app.vim.engine.options.scrolloff = rows;
    } else {
      toast.error(app, `scrolloff takes a number of lines: ${option}`);
    }
    return;
  }
  toast.error(app, `unknown option: ${option}`);
}

function set(app: App, args: string): Command[] {
  const commands: Command[] = [];
  for (const option of args.split(/\s+/u).filter((o) => o !== "")) {
    setOption(app, option, commands);
  }
  if (args.trim() === "") {
    const raw = app.note !== null && app.note.editor.mode() === "source" ? "raw" : "noraw";
    const nu = app.vim.numbers ? (app.vim.relative ? "rnu" : "nu") : "nonu";
    toast.info(app, `${raw} ${nu} wrap scrolloff=${app.vim.scrolloff}`);
  }
  app.syncViewport();
  return commands;
}

function ex(name: string, min: number, title: string, run: ExRun): { name: string; min: number; title: string; run: ExRun } {
  return { name, min, title, run };
}

export const EDITOR_EX = [
  ex("edit", 1, "open or make a note by title (Tab completes)", edit),
  ex("set", 2, "raw / noraw, nu / rnu (line numbers)", set),
  ex("suspend", 3, "suspend raven (job control; fg comes back)", () => [{ t: "suspend" }]),
];
