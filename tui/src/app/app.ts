import type { Mode } from "../core/editor/core";
import type { View } from "../core/editor/core";
import type { Follow } from "../core/editor/links";
import type { Action } from "../core/editor/types";
import { actionEdits } from "../core/editor/types";
import { NoteIndex, type Note, type SearchHit } from "../core/knowledge";
import type { Buffer, Rect } from "../view/buffer";
import type { Frame } from "../view/frame";
import { Theme } from "../view/theme";
import { NO_ATTACH, type AttachHooks } from "./attach/hooks";
import { attachHooks, installAttach } from "./attach/install";
import { graphHooks, installGraph } from "./graph/install";
import { hnoteHooks, installHnotes } from "./hnotes/install";
import { AttachState } from "./attach/state";
import type { Command, Event, MouseButton } from "./event";
import { ExportState } from "./export";
import { GraphState } from "./graph/state";
import { HnotesState } from "./hnotes/state";
import { Asked } from "./indexWorker";
import type { KeyMode } from "./keymap/types";
import { LinksState } from "./links";
import { NoteLockState } from "./notelock";
import { RefineAppState } from "./refine/state";
import { LIST, NOTE, type ScreenId } from "./screens/ids";
import type { Open } from "./screens/open";
import { ListState } from "./screens/listState";
import { TitleState } from "./screens/title";
import { ShellState } from "./shell/state";
import { SyncState, type Setup } from "./syncState";
import { VimState } from "./vim/state";
import * as hooks from "./hooks";
import * as core from "./appCore";

export const AUTOSAVE_MS = 800;
export const DELETED_ELSEWHERE = "deleted on another device: your unsaved text is kept in this copy";

export type Layout = {
  page: Rect;
  header: Rect | null;
  note: Rect;
  content: ScreenId;
  statusRow: Rect | null;
  commandRow: Rect | null;
};

export class App {
  noteLock = new NoteLockState();
  theme: Theme;
  size: [number, number];
  now = 0;
  notes: Note[] = [];
  loaded = false;
  list = new ListState();
  note: Open | null = null;
  modes = new Map<string, Mode>();
  index: NoteIndex = NoteIndex.empty();
  indexGeneration = 0;
  search = new Asked<SearchHit[]>();
  quickSwitch = new Asked<number[]>();
  focus: ScreenId = LIST;
  notice: string | null = null;
  fatal: string | null = null;
  quitting = false;
  clearScreen = false;
  needsDrawFlag = true;
  drewBefore = true;
  nextSeq = 0;
  pointerOwner: ScreenId | null = null;
  selectWhenListed: string | null = null;
  orphan: Open | null = null;
  sync = new SyncState();
  title = new TitleState();
  pendingSync: Setup | null = null;
  shell = new ShellState();
  refine = new RefineAppState();
  export = new ExportState();
  graph = new GraphState();
  attach = new AttachState();
  hnotes = new HnotesState();
  links = new LinksState();
  vim = new VimState();
  attachHooks: AttachHooks = hnoteHooks(graphHooks(attachHooks(NO_ATTACH)));

  constructor(theme: Theme = Theme.truecolor(), size: [number, number] = [80, 24]) {
    installAttach();
    installGraph();
    installHnotes();
    this.theme = theme;
    this.size = size;
  }

  init(): Command[] {
    return [{ t: "store", request: { t: "load" } }];
  }

  startSync(setup: Setup): Command[] {
    if (this.loaded) {
      return this.sync.start(setup, this.now);
    }
    this.pendingSync = setup;
    return [];
  }

  layout(): Layout {
    return hooks.layout(this);
  }

  view(frame: Frame): void {
    core.view(this, frame);
  }

  windowTitle(): string {
    return core.windowTitle(this);
  }

  mode(): KeyMode {
    return core.mode(this);
  }

  takeCount(): number | null {
    const count = this.shell.pending.count;
    this.shell.pending.count = null;
    return count;
  }

  needsDraw(): boolean {
    return this.needsDrawFlag;
  }

  requestDraw(): void {
    this.needsDrawFlag = true;
  }

  nothingChanged(): void {
    this.needsDrawFlag = this.drewBefore;
  }

  nextDeadline(): number | null {
    return core.nextDeadline(this);
  }

  autosaveDeadline(): number | null {
    return this.note === null || this.note.dirtyAt === null ? null : this.note.dirtyAt + AUTOSAVE_MS;
  }

  listLen(): number {
    return this.list.rows.length;
  }

  askSearch(query: string): Command[] {
    const generation = this.search.ask();
    return [{ t: "index", request: { t: "search", generation, query } }];
  }

  askQuickSwitch(query: string): Command[] {
    const generation = this.quickSwitch.ask();
    return [{ t: "index", request: { t: "quickSwitch", generation, query } }];
  }

  setFocus(screen: ScreenId): void {
    core.setFocus(this, screen);
  }

  openNote(id: string): Command[] {
    return hooks.openNote(this, id);
  }

  show(open: Open): Command[] {
    return core.show(this, open);
  }

  edit(action: Action): Command[] {
    return core.edit(this, action, actionEdits(action));
  }

  flushDraft(): Command[] {
    return core.flushDraft(this);
  }

  syncViewport(): void {
    core.syncViewport(this);
  }

  quit(): Command[] {
    this.quitting = true;
    const commands = this.flushDraft();
    commands.push({ t: "quit" });
    return commands;
  }

  runCommand(id: string): Command[] {
    return hooks.runCommand(this, id);
  }

  update(event: Event, now: number): Command[] {
    return core.update(this, event, now);
  }

  back(): Command[] {
    return hooks.back(this);
  }

  afterUndo(): Command[] {
    return hooks.afterUndo(this);
  }

  follow(f: Follow): Command[] {
    return hooks.follow(this, f);
  }

  showBacklinks(id: string): Command[] {
    return hooks.showBacklinks(this, id);
  }

  quickLookLine(line: string): Command[] | null {
    return hooks.quickLookLine(this, line);
  }

  enterAttachment(line: string): Command[] | null {
    return hooks.enterAttachment(this, line);
  }

  quickLook(srcs: string[]): Command[] {
    return hooks.quickLook(this, srcs);
  }

  closeQuickLook(): Command[] {
    return hooks.closeQuickLook(this);
  }

  paintEmbeds(open: Open, view: View, buffer: Buffer, text: Rect): void {
    hooks.paintEmbeds(this, open, view, buffer, text);
  }

  embedPress(button: MouseButton, row: number): Command[] | null {
    return hooks.embedPress(this, button, row);
  }

  hnotesChanged(): void {
    hooks.hnotesChanged(this);
  }
}

export { NOTE };
