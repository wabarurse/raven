import { UndoHistory } from "../core/editor/history";
import type { Note } from "../core/knowledge";
import { pulled } from "./apply";
import { DELETED_ELSEWHERE, type App } from "./app";
import { store, type Command, type StoreEvent } from "./event";
import type { IndexEvent } from "./indexWorker";
import { created as completionCreated } from "./screens/complete";
import { rebuild, searchAnswered, selectedId, setMode } from "./screens/list";
import { Open } from "./screens/open";
import { isTop } from "./shell/pages";
import * as toast from "./shell/toast";
import { notesChanged, setTrash, storeEvent } from "./shell/update";
import { insertIfEmpty } from "./vim/session";

function sameNotes(a: Note[], b: Note[]): boolean {
  return a.length === b.length && a.every((n, i) => JSON.stringify(n) === JSON.stringify(b[i]));
}

function setNotes(app: App, notes: Note[]): Command[] {
  app.indexGeneration += 1;
  const request: Command = { t: "index", request: { t: "notes", generation: app.indexGeneration, notes } };
  const created = app.selectWhenListed;
  app.selectWhenListed = null;
  const kept = selectedId(app);
  app.notes = notes;
  app.loaded = true;
  if (created !== null && app.list.mode === "trash") {
    setMode(app, "notes");
  }
  rebuild(app, created ?? kept, created !== null);
  let replaced = false;
  const commands: Command[] = [];
  const open = app.note;
  if (open !== null) {
    const note = notes.find((n) => n.id === open.id);
    if (note !== undefined) {
      open.title = note.title;
      const settled = open.dirtyAt === null && open.inFlight === null && !open.isUnsaved();
      if (settled && open.editor.text() !== note.content) {
        pulled(open, note.content);
        replaced = true;
      }
    } else {
      const unsaved = open.dirtyAt !== null || open.inFlight !== null || open.isUnsaved();
      const text = open.editor.text();
      app.note = null;
      if (unsaved && text !== "") {
        commands.push(store({ t: "keepCopy", title: open.title, content: text }));
        app.orphan = open;
      }
    }
  }
  if (replaced) {
    app.syncViewport();
  }
  commands.push(...notesChanged(app));
  commands.push(request);
  return commands;
}

export function onIndex(app: App, event: IndexEvent): Command[] {
  let shown = false;
  if (event.t === "indexed") {
    if (event.generation === app.indexGeneration) {
      app.index = event.index;
      shown = app.note !== null || isTop(app, "list");
    }
  } else if (event.t === "found") {
    app.search.accept(event.generation, event.index, event.hits);
  } else {
    app.quickSwitch.accept(event.generation, event.index, event.positions);
  }
  const answered = searchAnswered(app);
  if (!answered && !shown) {
    app.nothingChanged();
  }
  return [];
}

export function onStore(app: App, event: StoreEvent): Command[] {
  const lost = storeEvent(app, event);
  if (lost !== null) {
    app.shell.quietCopies += 1;
    return [store({ t: "keepCopy", title: lost.title, content: lost.editor.text() })];
  }
  switch (event.t) {
    case "trashed":
      if (app.loaded && sameNotes(event.notes, app.shell.trash)) {
        app.nothingChanged();
      } else {
        setTrash(app, event.notes);
      }
      return [];
    case "notes": {
      if (app.loaded && app.pendingSync === null && sameNotes(event.notes, app.notes)) {
        app.nothingChanged();
        return [];
      }
      const commands = setNotes(app, event.notes);
      const setup = app.pendingSync;
      if (setup !== null) {
        app.pendingSync = null;
        commands.push(...app.sync.start(setup, app.now));
      }
      return commands;
    }
    case "created": {
      app.selectWhenListed = event.note.id;
      const commands = app.show(new Open(event.note));
      if (app.vim.insertNew) {
        app.vim.insertNew = false;
        insertIfEmpty(app);
      }
      app.sync.localWrite(app.now);
      return commands;
    }
    case "kept":
      return kept(app, event.note);
    case "createdForLink":
      completionCreated(app, event.note, event.source, event.revision, event.from, event.head);
      app.sync.localWrite(app.now);
      return [];
    case "renamed":
      app.sync.localWrite(app.now);
      return [];
    case "undo":
      undo(app, event.id, event.bytes);
      return [];
    case "saved": {
      const open = app.note;
      if (open !== null && open.id === event.id && open.inFlight !== null && open.inFlight[0] === event.seq) {
        open.savedRevision = open.inFlight[1];
        open.inFlight = null;
        app.notice = null;
      }
      app.sync.localWrite(app.now);
      return [];
    }
    case "saveFailed": {
      const open = app.note;
      if (open !== null && open.id === event.id) {
        if (open.inFlight !== null && open.inFlight[0] === event.seq) {
          open.inFlight = null;
        }
        app.notice = `could not save: ${event.error}`;
      }
      return [];
    }
    case "failed":
      return [];
    case "kicked":
      if (app.sync.follower) {
        app.nothingChanged();
      } else {
        app.sync.localWrite(app.now);
      }
      return [];
    case "fatal":
      app.fatal = event.error;
      app.quitting = true;
      return [{ t: "quit" }];
  }
}

function kept(app: App, note: Note): Command[] {
  if (app.shell.quietCopies > 0) {
    app.shell.quietCopies -= 1;
    app.selectWhenListed = note.id;
    toast.info(app, DELETED_ELSEWHERE);
    app.sync.localWrite(app.now);
    return [];
  }
  const commands = app.flushDraft();
  const orphan = app.orphan;
  app.orphan = null;
  const open = orphan !== null && orphan.editor.text() === note.content ? orphan : new Open(note);
  const mode = open.editor.mode();
  open.id = note.id;
  open.title = note.title;
  open.savedRevision = open.editor.revision();
  open.dirtyAt = null;
  open.inFlight = null;
  app.selectWhenListed = note.id;
  commands.push(...app.show(open));
  if (app.note !== null) {
    app.note.editor.setMode(mode);
  }
  app.notice = DELETED_ELSEWHERE;
  app.sync.localWrite(app.now);
  return commands;
}

function undo(app: App, id: string, bytes: Uint8Array | null): void {
  const open = app.note;
  if (open !== null && open.id === id && !open.editor.hasHistory() && bytes !== null) {
    const history = UndoHistory.fromFile(bytes, open.editor.text());
    if (history !== null && open.editor.adoptHistory(history)) {
      open.openedDepth = open.editor.historyDepth()[0];
    }
  }
  app.nothingChanged();
}
