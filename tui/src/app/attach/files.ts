import type { FileAsset } from "../../store/repo";
import type { Answer, Info, Picture, PictureKey } from "./graphics";
import type { Probe } from "./probe";

export type FilesRequest =
  | { t: "list" }
  | { t: "attach"; note: string; paths: string[]; base: string; pasted: string | null }
  | { t: "attachClipboard"; note: string; base: string }
  | { t: "rename"; id: string; name: string }
  | { t: "delete"; id: string }
  | { t: "inspect"; src: string }
  | { t: "picture"; key: PictureKey }
  | { t: "save"; src: string; name: string; path: string; replace: boolean }
  | { t: "copyImage"; src: string }
  | { t: "open"; src: string }
  | { t: "quickLook"; srcs: string[] }
  | { t: "closeQuickLook" }
  | { t: "ahead"; key: PictureKey }
  | { t: "reveal"; src: string }
  | { t: "complete"; typed: string };

export type SaveError = { t: "exists"; typed: string } | { t: "failed"; why: string };

export type FilesEvent =
  | { t: "files"; files: FileAsset[] }
  | { t: "attached"; note: string; markdown: string[]; failed: string[] }
  | { t: "notFiles"; note: string; text: string }
  | { t: "renamed"; renamed: Answer<string> }
  | { t: "deleted"; deleted: Answer<string> }
  | { t: "info"; src: string; info: Answer<Info> }
  | { t: "picture"; key: PictureKey; picture: Answer<Picture> }
  | { t: "saved"; saved: { ok: true; data: string } | { ok: false; error: SaveError } }
  | { t: "copiedImage"; copied: Answer<[number, number]> }
  | { t: "opened"; opened: Answer<string> }
  | { t: "quickLook"; shown: Answer<boolean> }
  | { t: "completed"; typed: string; completed: string; candidates: string[] }
  | { t: "probed"; probe: Probe }
  | { t: "failed"; why: string };
