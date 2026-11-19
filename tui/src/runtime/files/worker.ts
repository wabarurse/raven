import { decode, dimensions, fastResize } from "../../core/image/decode";
import { encodePng } from "../../core/image/png";
import { crop, overlay, resize, type Raster } from "../../core/image/raster";
import { shrink } from "../../core/image/ink";
import { BACKGROUND_MARK, PREVIEW_SOURCE } from "../../app/hnotes/state";
import { cellsFor, fittedPixels, sliced, type Small } from "../../app/attach/encode";
import { emptyPdf, fileOf, isStrip, keyId, pageCount, pageSize, strip as stripOf, type Info, type PdfText, type Picture, type PictureKey } from "../../app/attach/graphics";
import { chain, openPdf } from "../../pages/index";
import type { Document, PageRenderer } from "../../pages/types";
import { err, ok, type Result } from "../../result";
import type { BlobDir, Store } from "../../store/repo";
import { load, pictureBytes, type Loaded } from "./load";
import { pdfText } from "./pdfText";

export const PAGES_KEPT_BYTES = 64 * 1024 * 1024;
export const RENDERER_ENV = "RAVEN_TUI_PDF_RENDERER";

export function onBackground(preview: Raster, background: Raster): Raster {
  let opaque = true;
  for (let i = 3; i < preview.data.length; i += 4) {
    if (preview.data[i] !== 255) {
      opaque = false;
      break;
    }
  }
  return opaque ? preview : overlay(resize(background, preview.width, preview.height), preview);
}

export class Pictures {
  decoded: [string, Raster] | null = null;
  pdf: [string, PdfText] | null = null;
  renderers: PageRenderer[] | null = null;
  only: string | null;
  document: [string, string, Document] | null = null;
  pages: [string, Raster][] = [];
  pagesBytes = 0;
  later: PictureKey[] = [];
  handed: string[] = [];
  rendered: [number, number][] = [];

  constructor(private store: Store, private blobs: BlobDir, only: string | null) {
    this.only = only;
  }

  useRenderers(only: string | null): void {
    this.only = only === null || only === "" ? null : only;
    this.renderers = null;
    this.dropDocument();
    this.pdf = null;
    this.pages = [];
    this.pagesBytes = 0;
  }

  dropDocument(): void {
    if (this.document !== null) {
      this.document[2].close();
    }
    this.document = null;
  }

  image(src: string): Result<Raster, string> {
    if (this.decoded !== null && this.decoded[0] === src) {
      return ok(this.decoded[1]);
    }
    const loaded = load(this.store, this.blobs, src);
    if (!loaded.ok) {
      return loaded;
    }
    const bytes = pictureBytes(this.blobs, loaded.data);
    if (!bytes.ok) {
      return bytes;
    }
    const decoded = decode(bytes.data);
    if (!decoded.ok) {
      return decoded;
    }
    let image = decoded.data;
    const mark = src.indexOf(BACKGROUND_MARK);
    if (mark >= 0) {
      const paperBytes = this.blobs.read(src.slice(mark + BACKGROUND_MARK.length));
      const paper = paperBytes === null ? null : decode(paperBytes);
      if (paper !== null && paper.ok) {
        image = onBackground(image, paper.data);
      }
    }
    this.decoded = [src, image];
    return ok(image);
  }

  doc(src: string): Result<[string, Document], string> {
    if (this.document === null || this.document[0] !== src) {
      this.dropDocument();
      const loaded = load(this.store, this.blobs, src);
      if (!loaded.ok) {
        return loaded;
      }
      if (loaded.data.kind !== "pdf") {
        return err("not a pdf");
      }
      const head = new TextDecoder("latin1").decode(loaded.data.bytes.subarray(0, 1028));
      if (!head.includes("%PDF-")) {
        return err("this pdf could not be read");
      }
      if (this.renderers === null) {
        this.renderers = chain(this.only);
      }
      const opened = openPdf(this.renderers, loaded.data.bytes);
      if (!opened.ok) {
        return opened;
      }
      this.document = [src, opened.data[0], opened.data[1]];
    }
    return ok([this.document[1], this.document[2]]);
  }

  inspectNow(src: string): Result<Info, string> | null {
    const loaded = load(this.store, this.blobs, src);
    if (!loaded.ok) {
      return loaded;
    }
    if (loaded.data.kind === "pdf") {
      return this.pdf !== null && this.pdf[0] === src ? ok({ t: "pdf", pdf: this.pdf[1] }) : null;
    }
    return this.inspectLoaded(loaded.data);
  }

  inspectLoaded(loaded: Loaded): Result<Info, string> {
    if (loaded.kind === "image") {
      const size = dimensions(loaded.bytes);
      return size.ok ? ok({ t: "image", width: size.data[0], height: size.data[1] }) : size;
    }
    const bytes = pictureBytes(this.blobs, loaded);
    const size = bytes.ok ? dimensions(bytes.data) : null;
    return ok({ t: "video", thumbnail: size !== null && size.ok ? size.data : null });
  }

  async inspect(src: string): Promise<Result<Info, string>> {
    const loaded = load(this.store, this.blobs, src);
    if (!loaded.ok) {
      return loaded;
    }
    if (loaded.data.kind !== "pdf") {
      return this.inspectLoaded(loaded.data);
    }
    if (this.pdf !== null && this.pdf[0] === src) {
      return ok({ t: "pdf", pdf: this.pdf[1] });
    }
    const text = await pdfText(loaded.data.bytes);
    const pdf = text.ok ? text.data : emptyPdf();
    const opened = this.doc(src);
    if (opened.ok) {
      const [name, document] = opened.data;
      const count = document.pages() ?? Math.max(1, pdf.pages.length);
      const first = document.pageSize(1);
      for (let page = 1; page <= count; page++) {
        const [w, h] = document.pageSize(page) ?? first ?? [612, 792];
        pdf.sizes.push([Math.round(w), Math.round(h)]);
      }
      pdf.renderer = name;
    }
    if (pdf.pages.length === 0 && pdf.sizes.length === 0 && !text.ok) {
      return text;
    }
    this.pdf = [src, pdf];
    return ok({ t: "pdf", pdf });
  }

  pageImage(src: string, page: number, width: number): Result<Raster, string> {
    const key = `${src}|${String(page)}|${String(width)}`;
    const at = this.pages.findIndex(([k]) => k === key);
    const held = this.pages[at];
    if (held !== undefined) {
      this.pages.splice(at, 1);
      this.pages.push(held);
      return ok(held[1]);
    }
    const id = fileOf(src);
    const disk = id === null ? null : `files/${id}/pages/${String(page)}-${String(width)}.png`;
    const bytes = disk === null ? null : this.blobs.read(disk);
    const cached = bytes === null ? null : decode(bytes);
    let image: Raster;
    if (cached !== null && cached.ok) {
      image = cached.data;
    } else {
      const opened = this.doc(src);
      if (!opened.ok) {
        return opened;
      }
      const [renderer, document] = opened.data;
      const rendered = document.render(page, width);
      if (!rendered.ok) {
        return rendered;
      }
      image = rendered.data;
      this.rendered.push([page, width]);
      if (renderer !== "coregraphics" && disk !== null) {
        this.blobs.write(disk, encodePng(image));
      }
    }
    this.pagesBytes += image.data.length;
    this.pages.push([key, image]);
    while (this.pagesBytes > PAGES_KEPT_BYTES && this.pages.length > 1) {
      const old = this.pages.shift();
      if (old !== undefined) {
        this.pagesBytes = Math.max(0, this.pagesBytes - old[1].data.length);
      }
    }
    return ok(image);
  }

  async picture(key: PictureKey): Promise<Result<Picture, string>> {
    if (key.page > 0 && key.graphics !== "off") {
      const info = await this.inspect(key.src);
      if (!info.ok) {
        return info;
      }
    }
    const now = this.pictureNow(key);
    return now ?? err("this pdf's pages cannot be drawn here");
  }

  pictureNow(key: PictureKey): Result<Picture, string> | null {
    if (key.graphics === "off") {
      return err("images are switched off");
    }
    let source: Raster;
    if (key.page > 0) {
      const info = this.inspectNow(key.src);
      if (info === null) {
        return null;
      }
      if (!info.ok) {
        return info;
      }
      if (info.data.t !== "pdf") {
        return err("not a pdf");
      }
      const size = pageSize(info.data.pdf, key.page);
      if (size === null) {
        return err("this pdf's pages cannot be drawn here");
      }
      const width = isStrip(key) ? stripOf(size, key.cols, key.zoom, key.cell).pixels[0] : fittedPixels(size, { cols: key.cols, rows: key.rows }, key.cell)[0];
      const image = this.pageImage(key.src, key.page, width);
      if (!image.ok) {
        return image;
      }
      source = image.data;
    } else {
      const image = this.image(key.src);
      if (!image.ok) {
        return image;
      }
      source = image.data;
    }
    const hnote = key.src.startsWith(PREVIEW_SOURCE);
    const smallOf = (img: Raster): Small | null => (hnote ? (cells) => shrink(img, Math.max(1, cells[0]), Math.max(1, cells[1]) * 2) : null);
    if (!isStrip(key)) {
      const made = sliced(source, { cols: Math.max(1, key.cols), rows: Math.max(1, key.rows) }, key.cell, key.graphics, key.tmux, smallOf(source), fastResize);
      return made.ok ? ok({ rows: made.data[0], size: made.data[1], firstRow: 0 }) : made;
    }
    const size: [number, number] = key.page > 0 && this.pdf !== null ? (pageSize(this.pdf[1], key.page) ?? [source.width, source.height]) : [source.width, source.height];
    return this.stripPicture(key, source, size, smallOf);
  }

  stripPicture(key: PictureKey, source: Raster, size: [number, number], smallOf: (img: Raster) => Small | null): Result<Picture, string> {
    const s = stripOf(size, key.cols, key.zoom, key.cell);
    const [stripW, stripH] = s.pixels;
    const cellW = Math.max(1, key.cell[0]);
    const cellH = Math.max(1, key.cell[1]);
    const viewW = Math.max(1, key.cols) * cellW;
    const x = stripW > viewW ? Math.min(Math.max(0, Math.floor((stripW * Math.min(key.centre[0], 1000)) / 1000) - Math.floor(viewW / 2)), stripW - viewW) : 0;
    const w = Math.min(stripW, viewW);
    let firstRow = 0;
    let y = 0;
    let h = stripH;
    if (key.band !== null) {
      firstRow = Math.min(key.band[0], Math.max(0, s.rows - 1));
      y = Math.min(firstRow * cellH, Math.max(0, stripH - 1));
      h = Math.min(Math.max(1, key.band[1]) * cellH, stripH - y);
    }
    const sw = source.width;
    const sh = source.height;
    const fx = sw / Math.max(1, stripW);
    const fy = sh / Math.max(1, stripH);
    const part = (at: number, f: number, most: number): number => Math.trunc(Math.min(Math.round(at * f), most));
    const cx = part(x, fx, sw - 1);
    const cy = part(y, fy, sh - 1);
    const cw = Math.max(1, part(x + w, fx, sw) - cx);
    const ch = Math.max(1, part(y + h, fy, sh) - cy);
    const whole = cx === 0 && cy === 0 && cw === sw && ch === sh;
    let cut = whole ? source : crop(source, cx, cy, cw, ch);
    if (key.graphics !== "halfblocks" && !(cut.width === w && cut.height === h)) {
      cut = fastResize(cut, w, h);
    }
    const [cols, rowsPx] = cellsFor([w, h], key.cell);
    const made = sliced(cut, { cols, rows: rowsPx }, key.cell, key.graphics, key.tmux, smallOf(cut), fastResize);
    return made.ok ? ok({ rows: made.data[0], size: made.data[1], firstRow }) : made;
  }

  planNeighbours(key: PictureKey): void {
    if (key.page === 0) {
      return;
    }
    const count = this.pdf !== null && this.pdf[0] === key.src ? pageCount(this.pdf[1]) : 0;
    this.later = [];
    for (const page of [key.page + 1, key.page - 1]) {
      if (page >= 1 && page <= count) {
        this.later.push({ ...key, page });
      }
    }
  }

  hand(key: PictureKey): void {
    this.handed.push(keyId(key));
    if (this.handed.length > 256) {
      this.handed.shift();
    }
  }

  async idle(): Promise<{ key: PictureKey; picture: Picture }[]> {
    const later = this.later;
    this.later = [];
    const out: { key: PictureKey; picture: Picture }[] = [];
    for (const key of later) {
      if (this.handed.includes(keyId(key))) {
        continue;
      }
      const picture = await this.picture(key);
      if (picture.ok) {
        this.hand(key);
        out.push({ key, picture: picture.data });
      }
    }
    return out;
  }
}
