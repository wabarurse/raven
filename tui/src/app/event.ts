import type { Note } from "../core/knowledge";
import type { ErrorKind, Progress, Status } from "../net/status";
import type { IndexEvent, IndexRequest } from "./indexWorker";
import type { KeyEvent } from "./keys";
import type { Secret } from "../store/settings";
import type { ExportEvent, ExportRequest } from "./export";
import type { RefineEvent, RefineRequest } from "./refine/state";
import type { RemoteEvent, RemoteRequest } from "./remote/types";
import type { FilesEvent, FilesRequest } from "./attach/files";
import type { GraphEvent, GraphRequest } from "./graph/model";

export type MouseButton = "left" | "right" | "middle";

export type MouseKind =
  | { t: "down"; button: MouseButton }
  | { t: "up"; button: MouseButton }
  | { t: "drag"; button: MouseButton }
  | { t: "moved" }
  | { t: "scrollDown" }
  | { t: "scrollUp" }
  | { t: "scrollLeft" }
  | { t: "scrollRight" };

export type MouseEvent = { kind: MouseKind; column: number; row: number; shift: boolean; alt: boolean; ctrl: boolean };

export type SyncShared = { status: Status; kind: ErrorKind | null; syncedAt: number | null };

export type SyncEvent =
  | { t: "status"; status: Status; kind: ErrorKind | null }
  | { t: "progress"; progress: Progress | null }
  | { t: "synced" }
  | { t: "remoteChanged" }
  | { t: "finished" }
  | { t: "shared"; shared: SyncShared };

export type SyncRequest = { t: "run" } | { t: "setServer"; server: string } | { t: "setToken"; token: Secret };

export type StoreRequest =
  | { t: "load" }
  | { t: "create" }
  | { t: "createForLink"; title: string; source: string; revision: number; from: number; head: number }
  | { t: "rename"; id: string; title: string }
  | { t: "save"; id: string; content: string; seq: number }
  | { t: "keepCopy"; title: string; content: string }
  | { t: "createTitled"; title: string }
  | { t: "bookmark"; id: string; on: boolean }
  | { t: "trash"; id: string }
  | { t: "restore"; id: string }
  | { t: "setPublic"; id: string; on: boolean }
  | { t: "deleteForever"; id: string }
  | { t: "saveUndo"; id: string; bytes: Uint8Array }
  | { t: "loadUndo"; id: string };

export type StoreEvent =
  | { t: "notes"; notes: Note[] }
  | { t: "created"; note: Note }
  | { t: "kept"; note: Note }
  | { t: "trashed"; notes: Note[] }
  | { t: "createdForLink"; note: Note; source: string; revision: number; from: number; head: number }
  | { t: "renamed" }
  | { t: "saved"; id: string; seq: number }
  | { t: "saveFailed"; id: string; seq: number; error: string }
  | { t: "undo"; id: string; bytes: Uint8Array | null }
  | { t: "failed"; error: string }
  | { t: "kicked" }
  | { t: "fatal"; error: string };

export type Event =
  | { t: "key"; key: KeyEvent }
  | { t: "mouse"; mouse: MouseEvent }
  | { t: "paste"; text: string }
  | { t: "resize"; width: number; height: number }
  | { t: "tick" }
  | { t: "store"; event: StoreEvent }
  | { t: "sync"; event: SyncEvent }
  | { t: "index"; event: IndexEvent }
  | { t: "clipboard"; text: string | null }
  | { t: "notice"; text: string }
  | { t: "copyFailed" }
  | { t: "focusGained" }
  | { t: "terminate" }
  | { t: "refine"; event: RefineEvent }
  | { t: "export"; event: ExportEvent }
  | { t: "remote"; event: RemoteEvent }
  | FilesEventLike;

export type FilesEventLike = { t: "files"; event: FilesEvent } | { t: "graph"; event: GraphEvent };

export type Command =
  | { t: "store"; request: StoreRequest }
  | { t: "index"; request: IndexRequest }
  | { t: "openUrl"; url: string }
  | { t: "copy"; text: string }
  | { t: "readClipboard" }
  | { t: "refreshClipboard" }
  | { t: "suspend" }
  | { t: "saveSetting"; key: string; value: unknown }
  | { t: "removeSetting"; key: string }
  | { t: "editSettings" }
  | { t: "sync"; request: SyncRequest }
  | { t: "refine"; request: RefineRequest }
  | { t: "export"; request: ExportRequest }
  | { t: "remote"; request: RemoteRequest }
  | { t: "files"; request: FilesRequest }
  | { t: "graph"; request: GraphRequest }
  | { t: "quit" };

export function store(request: StoreRequest): Command {
  return { t: "store", request };
}
