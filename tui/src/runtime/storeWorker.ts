import type { StoreEvent, StoreRequest } from "../app/event";
import { CREATE_FAILED } from "../app/screens/complete";
import { RENAME_FAILED } from "../app/screens/title";
import { storeErrorText, type StoreError } from "../store/errors";
import type { Store } from "../store/repo";
import { loadUndo, removeUndo, saveUndo } from "../store/undo";

function snapshot(store: Store): StoreEvent {
  return { t: "notes", notes: store.listNotes() };
}

function trash(store: Store): StoreEvent {
  return { t: "trashed", notes: store.listTrashedNotes() };
}

function failed(what: string, error: StoreError): StoreEvent[] {
  return [{ t: "failed", error: `${what}: ${storeErrorText(error)}` }];
}

export function handle(store: Store, request: StoreRequest): StoreEvent[] {
  switch (request.t) {
    case "load":
      return [snapshot(store), trash(store)];
    case "create": {
      const r = store.createNote({});
      return r.ok ? [{ t: "created", note: r.data }, snapshot(store)] : failed("could not create a note", r.error);
    }
    case "keepCopy": {
      const title = `${request.title} (conflict copy ${store.nowIso().replace(/[:.]/g, "-")})`;
      const r = store.createNote({ title, content: request.content });
      return r.ok ? [{ t: "kept", note: r.data }, snapshot(store)] : [{ t: "failed", error: `could not keep the unsaved text: ${storeErrorText(r.error)}` }];
    }
    case "createTitled": {
      const r = store.createNote({ title: request.title });
      return r.ok ? [{ t: "created", note: r.data }, snapshot(store)] : failed("could not create a note", r.error);
    }
    case "createForLink": {
      const r = store.createNote({ title: request.title });
      if (!r.ok) {
        return [{ t: "failed", error: CREATE_FAILED }];
      }
      return [{ t: "createdForLink", note: r.data, source: request.source, revision: request.revision, from: request.from, head: request.head }, snapshot(store)];
    }
    case "rename": {
      const r = store.updateNote(request.id, { title: request.title });
      return r.ok ? [{ t: "renamed" }, snapshot(store)] : [{ t: "failed", error: RENAME_FAILED }];
    }
    case "save": {
      const r = store.updateNote(request.id, { content: request.content });
      if (!r.ok) {
        return [{ t: "saveFailed", id: request.id, seq: request.seq, error: storeErrorText(r.error) }];
      }
      if (r.data === null) {
        return [{ t: "saveFailed", id: request.id, seq: request.seq, error: "this note no longer exists" }];
      }
      return [{ t: "saved", id: request.id, seq: request.seq }, snapshot(store)];
    }
    case "bookmark": {
      const r = store.updateNote(request.id, { isBookmarked: request.on });
      return r.ok ? [snapshot(store)] : failed("could not change the bookmark", r.error);
    }
    case "setPublic": {
      const r = store.updateNote(request.id, { isPublic: request.on });
      return r.ok ? [snapshot(store)] : failed("could not change the public link", r.error);
    }
    case "trash": {
      const r = store.deleteNote(request.id);
      return r.ok ? [snapshot(store), trash(store)] : failed("could not move the note to trash", r.error);
    }
    case "restore": {
      const r = store.restoreNote(request.id);
      return r.ok ? [snapshot(store), trash(store)] : failed("could not restore the note", r.error);
    }
    case "deleteForever": {
      const r = store.hardDeleteNote(request.id);
      if (!r.ok) {
        return failed("could not delete the note", r.error);
      }
      const dir = store.undoDir();
      if (dir !== null) {
        removeUndo(dir, request.id);
      }
      return [trash(store)];
    }
    case "saveUndo": {
      const dir = store.undoDir();
      if (dir === null) {
        return [];
      }
      const r = saveUndo(dir, request.id, request.bytes);
      return r.ok ? [] : failed("could not keep the undo history", r.error);
    }
    case "loadUndo": {
      const dir = store.undoDir();
      return [{ t: "undo", id: request.id, bytes: dir === null ? null : loadUndo(dir, request.id) }];
    }
  }
}
