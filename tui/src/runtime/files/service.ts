import type { ChildProcess } from "node:child_process";
import { attachmentMarkdown, FILE_GONE, stableFileUrl, validFileName } from "../../core/attachments";
import { encodePng } from "../../core/image/png";
import type { FilesEvent, FilesRequest } from "../../app/attach/files";
import type { Answer, Picture, PictureKey } from "../../app/attach/graphics";
import { cleanPath } from "../../app/attach/paths";
import { storeErrorText } from "../../store/errors";
import type { BlobDir, Store } from "../../store/repo";
import type { Printer } from "../printer";
import type { ClipboardPictures } from "./clipboardImage";
import { attachOne, complete, openCommand, revealCommand, run, save, shownPath } from "./ops";
import { Pictures } from "./worker";
import { load } from "./load";

export const PASTED_NAME = "image.png";
export const NO_CLIPBOARD_IMAGE = "there is no image on the clipboard";

let quickLookChild: ChildProcess | null = null;

export function closeQuickLookNow(): void {
  if (quickLookChild !== null) {
    quickLookChild.kill("SIGTERM");
    quickLookChild = null;
  }
}

export class FilesService {
  pictures: Pictures;
  quickLook: ChildProcess | null = null;
  quickLookShown = false;
  opened: string[] = [];
  quickLooks: string[][] = [];
  quickLooksClosed = 0;
  revealed: string[] = [];

  constructor(private store: Store, private blobs: BlobDir, private printer: Printer, private clipboard: ClipboardPictures, only: string | null) {
    this.pictures = new Pictures(store, blobs, only);
  }

  list(): FilesEvent {
    return { t: "files", files: this.store.listFiles() };
  }

  closeQuickLook(): boolean {
    if (!this.quickLookShown) {
      return false;
    }
    this.quickLookShown = false;
    if (this.quickLook !== null) {
      this.quickLook.kill("SIGTERM");
      if (quickLookChild === this.quickLook) {
        quickLookChild = null;
      }
      this.quickLook = null;
    }
    this.quickLooksClosed += 1;
    return true;
  }

  openQuickLook(srcs: string[]): { ok: true; data: boolean } | { ok: false; error: string } {
    this.closeQuickLook();
    const paths: string[] = [];
    for (const src of srcs) {
      const shown = shownPath(this.store, this.blobs, src);
      if (!shown.ok) {
        return shown;
      }
      paths.push(shown.data[1]);
    }
    if (paths.length === 0) {
      return { ok: false, error: "nothing to show" };
    }
    this.quickLooks.push(paths);
    const o = this.printer.opener;
    if (o.t === "none") {
      this.quickLookShown = true;
      return { ok: true, data: true };
    }
    if (o.t === "system" && process.platform !== "darwin") {
      return { ok: false, error: "quick look needs macOS \u00b7 o opens it" };
    }
    const program = o.t === "program" ? o.program : "/usr/bin/qlmanage";
    const child = run(program, ["-p", ...paths]);
    if (!child.ok) {
      return { ok: false, error: `quick look did not open: ${child.error}` };
    }
    quickLookChild = child.data;
    this.quickLook = child.data;
    this.quickLookShown = true;
    return { ok: true, data: true };
  }

  launch(command: [string, string[]] | null, name: string, failed: string): { ok: true; data: string } | { ok: false; error: string } {
    if (command === null) {
      return { ok: true, data: name };
    }
    const child = run(command[0], command[1]);
    return child.ok ? { ok: true, data: name } : { ok: false, error: `${failed}: ${child.error}` };
  }

  async answer(request: FilesRequest): Promise<FilesEvent[]> {
    const now = this.answerNow(request);
    if (now !== null) {
      return now;
    }
    if (request.t === "inspect") {
      return [{ t: "info", src: request.src, info: await this.pictures.inspect(request.src) }];
    }
    if (request.t === "picture") {
      return [this.pictureEvent(request.key, await this.pictures.picture(request.key))];
    }
    return [];
  }

  pictureEvent(key: PictureKey, picture: Answer<Picture>): FilesEvent {
    if (picture.ok) {
      this.pictures.hand(key);
      this.pictures.planNeighbours(key);
    }
    return { t: "picture", key, picture };
  }

  answerNow(request: FilesRequest): FilesEvent[] | null {
    switch (request.t) {
      case "list":
        return [this.list()];
      case "attach": {
        const markdown: string[] = [];
        const failed: string[] = [];
        let files = 0;
        for (const path of request.paths) {
          const one = attachOne(this.store, this.blobs, this.printer, path, request.base);
          if (one.ok) {
            markdown.push(one.data);
            files += 1;
          } else if (one.error !== null) {
            failed.push(one.error);
            files += 1;
          } else {
            failed.push(`${cleanPath(path)} (no such file)`);
          }
        }
        if (files === 0 && request.pasted !== null) {
          return [{ t: "notFiles", note: request.note, text: request.pasted }];
        }
        return [{ t: "attached", note: request.note, markdown, failed }, this.list()];
      }
      case "attachClipboard": {
        const image = this.clipboard.get();
        if (image === null) {
          return [{ t: "failed", why: NO_CLIPBOARD_IMAGE }];
        }
        const id = this.store.createFileFromBytes(this.blobs, PASTED_NAME, "image/png", encodePng(image));
        if (!id.ok) {
          return [{ t: "failed", why: storeErrorText(id.error) }];
        }
        const text = attachmentMarkdown(PASTED_NAME, stableFileUrl(request.base, id.data), "image/png");
        return [{ t: "attached", note: request.note, markdown: [text], failed: [] }, this.list()];
      }
      case "rename": {
        const name = validFileName(request.name);
        let renamed: { ok: true; data: string } | { ok: false; error: string };
        if (!name.ok) {
          renamed = name;
        } else {
          const r = this.store.renameFile(request.id, name.data);
          renamed = !r.ok ? { ok: false, error: storeErrorText(r.error) } : r.data === null ? { ok: false, error: FILE_GONE } : { ok: true, data: r.data.name };
        }
        return [{ t: "renamed", renamed }, this.list()];
      }
      case "delete": {
        const file = this.store.getFile(request.id);
        const d = this.store.deleteFile(request.id);
        const event: FilesEvent = d.ok ? { t: "deleted", deleted: { ok: true, data: file === null ? "" : file.name } } : { t: "deleted", deleted: { ok: false, error: storeErrorText(d.error) } };
        return [event, this.list()];
      }
      case "inspect": {
        const info = this.pictures.inspectNow(request.src);
        return info === null ? null : [{ t: "info", src: request.src, info }];
      }
      case "picture": {
        const picture = this.pictures.pictureNow(request.key);
        return picture === null ? null : [this.pictureEvent(request.key, picture)];
      }
      case "save":
        return [{ t: "saved", saved: save(this.store, this.blobs, this.printer, request.src, request.name, request.path, request.replace) }];
      case "copyImage": {
        const image = this.pictures.image(request.src);
        if (!image.ok) {
          return [{ t: "copiedImage", copied: image }];
        }
        const set = this.clipboard.set(image.data);
        return [{ t: "copiedImage", copied: set.ok ? { ok: true, data: [image.data.width, image.data.height] } : set }];
      }
      case "open": {
        const shown = this.openTarget(request.src);
        if (!shown.ok) {
          return [{ t: "opened", opened: shown }];
        }
        this.opened.push(shown.data[1]);
        return [{ t: "opened", opened: this.launch(openCommand(this.printer, shown.data[1]), shown.data[0], "could not open it") }];
      }
      case "quickLook":
        return [{ t: "quickLook", shown: this.openQuickLook(request.srcs) }];
      case "closeQuickLook":
        return this.closeQuickLook() ? [{ t: "quickLook", shown: { ok: true, data: false } }] : [];
      case "ahead":
        this.pictures.planNeighbours(request.key);
        return [];
      case "reveal": {
        const shown = shownPath(this.store, this.blobs, request.src);
        if (!shown.ok) {
          return [{ t: "opened", opened: shown }];
        }
        this.revealed.push(shown.data[1]);
        return [{ t: "opened", opened: this.launch(revealCommand(this.printer, shown.data[1]), shown.data[0], "could not show it") }];
      }
      case "complete": {
        const [completed, candidates] = complete(this.printer, request.typed);
        return [{ t: "completed", typed: request.typed, completed, candidates }];
      }
    }
  }

  openTarget(src: string): { ok: true; data: [string, string] } | { ok: false; error: string } {
    const loaded = load(this.store, this.blobs, src);
    return loaded.ok ? shownPath(this.store, this.blobs, src) : loaded;
  }

  async idle(): Promise<FilesEvent[]> {
    const ahead = await this.pictures.idle();
    return ahead.map(({ key, picture }) => ({ t: "picture", key, picture: { ok: true, data: picture } }));
  }
}
