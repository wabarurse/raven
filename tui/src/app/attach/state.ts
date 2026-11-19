import { attachmentKind, type Kind, type Position } from "../../core/attachments";
import type { FileAsset } from "../../store/repo";
import type { Rect } from "../../view/buffer";
import type { ScreenId } from "../screens/ids";
import { NOTE } from "../screens/ids";
import { Sizer } from "./embed";
import type { FilesRequest } from "./files";
import { boxedKey, keyId, type Answer, type Graphics, type Info, type Picture, type PictureKey } from "./graphics";
import { AUTO, defaultProbe, type ImagesMode } from "./probe";

export const PICTURES_KEPT = 256;

export type Dialog =
  | { t: "attach"; note: string; path: string; hints: string[] }
  | { t: "save"; src: string; name: string; path: string; exists: boolean; hints: string[] }
  | { t: "rename"; id: string; name: string; error: string | null }
  | { t: "picker"; note: string; query: string; selected: number }
  | { t: "actions"; id: string; name: string; selected: number; catalog: boolean }
  | { t: "find"; query: string };

export type Find = { query: string; pages: number[]; at: number };

export type ViewerFit = { t: "page" } | { t: "width" } | { t: "zoom"; zoom: number };

export type Viewer = {
  src: string;
  name: string;
  kind: Kind;
  returnTo: ScreenId;
  fit: ViewerFit;
  zoom: number;
  centreX: number;
  scroll: number;
  page: number;
  textLayer: boolean;
  line: number;
  anchor: number | null;
  top: number;
  outline: number | null;
  find: Find | null;
  pending: Position | null;
  linesShown: number[];
  body: Rect;
  stripRows: number;
  viewRows: number;
  dragged: [number, number] | null;
};

export function kindOf(file: FileAsset): Kind {
  return attachmentKind(file.mimeType, file.name) ?? "image";
}

export class AttachState {
  files: FileAsset[] = [];
  listed = false;
  mode: ImagesMode = AUTO;
  graphics: Graphics;
  cell: [number, number];
  terminal = "";
  cache: unknown = null;
  textSizing = false;
  textSizingForced: boolean | null = null;
  info = new Map<string, Answer<Info>>();
  askedInfo = new Set<string>();
  pictures = new Map<string, Answer<Picture>>();
  askedPictures = new Set<string>();
  wanted: FilesRequest[] = [];
  sizer: Sizer;
  dialog: Dialog | null = null;
  dialogReturn: ScreenId = NOTE;
  viewer: Viewer | null = null;
  pdfPages = new Map<string, number>();
  attachDir = "~/";
  saveDir = "~";
  lastSave: [string, string] | null = null;
  tmux = false;
  enterOnAttachment = "auto";
  quickLookOpen = false;
  ahead: string | null = null;

  constructor() {
    const probe = defaultProbe();
    this.graphics = probe.graphics;
    this.cell = probe.cell;
    this.sizer = new Sizer(probe.graphics, probe.cell);
  }

  key(src: string, cols: number, rows: number): PictureKey {
    return { ...boxedKey(src, cols, rows, this.graphics, this.cell), tmux: this.tmux };
  }

  enterOpensQuickLook(): boolean {
    if (this.enterOnAttachment === "quicklook") {
      return true;
    }
    if (this.enterOnAttachment === "viewer") {
      return false;
    }
    return process.platform === "darwin" && this.graphics === "halfblocks";
  }

  infoOf(src: string): Answer<Info> | null {
    if (!this.info.has(src) && !this.askedInfo.has(src)) {
      this.askedInfo.add(src);
      this.wanted.push({ t: "inspect", src });
    }
    return this.info.get(src) ?? null;
  }

  pictureOf(key: PictureKey): Answer<Picture> | null {
    const id = keyId(key);
    if (!this.pictures.has(id) && !this.askedPictures.has(id)) {
      this.askedPictures.add(id);
      this.wanted.push({ t: "picture", key });
    }
    return this.pictures.get(id) ?? null;
  }

  shownPage(key: PictureKey): void {
    const id = keyId(key);
    if (key.page > 0 && this.ahead !== id) {
      this.ahead = id;
      if (this.pictures.has(id)) {
        this.wanted.push({ t: "ahead", key });
      }
    }
  }

  takeWanted(): FilesRequest[] {
    const out = this.wanted;
    this.wanted = [];
    return out;
  }

  listedFiles(query: string): FileAsset[] {
    const q = query.toLowerCase();
    const files = this.files.filter((f) => attachmentKind(f.mimeType, f.name) !== null && f.name.toLowerCase().includes(q));
    return files.sort((a, b) => {
      const an = a.name.toLowerCase();
      const bn = b.name.toLowerCase();
      if (an !== bn) {
        return an < bn ? -1 : 1;
      }
      return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
    });
  }

  file(id: string): FileAsset | null {
    return this.files.find((f) => f.id === id) ?? null;
  }

  forgetFailures(): void {
    for (const [k, v] of [...this.info]) {
      if (!v.ok) {
        this.info.delete(k);
      }
    }
    for (const [k, v] of [...this.pictures]) {
      if (!v.ok) {
        this.pictures.delete(k);
      }
    }
    this.askedInfo = new Set([...this.askedInfo].filter((s) => this.info.has(s)));
    this.askedPictures = new Set([...this.askedPictures].filter((s) => this.pictures.has(s)));
  }

  setGraphics(graphics: Graphics, cell: [number, number]): void {
    this.graphics = graphics;
    this.cell = cell;
    this.sizer.setGraphics(graphics, cell);
    this.pictures.clear();
    this.askedPictures.clear();
  }
}
