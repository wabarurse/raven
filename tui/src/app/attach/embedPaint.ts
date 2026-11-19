import { embedKind, embedName as coreEmbedName, embedsIn } from "../../core/attachments";
import { viewRowEmbed, viewRowSegs, type View } from "../../core/editor/core";
import { bg, fg, style, type Buffer, type Rect, type Style } from "../../view/buffer";
import type { Theme } from "../../view/theme";
import { fit } from "../../view/widgets";
import type { App } from "../app";
import type { Command, MouseButton } from "../event";
import type { Open } from "../screens/open";
import { fileLinks, lineText } from "./caret";
import { renderRows } from "./encode";
import { PDF_HINT, PDF_PICTURE_HINT, READING_PDF, shownPage, VIDEO_HINT, wrapped } from "./embed";
import { pageCount, sourceKey, type PictureKey } from "./graphics";
import type { AttachState } from "./state";

export function say(buffer: Buffer, area: Rect, row: number, text: string, s: Style): void {
  if (row < area.height && area.width > 0) {
    buffer.setStringn(area.x, area.y + row, fit(text, area.width), area.width, s);
  }
}

export function drawPicture(attach: AttachState, key: PictureKey, area: Rect, skip: number, buffer: Buffer, quiet: Style): void {
  const picture = attach.pictureOf(key);
  if (picture === null) {
    return;
  }
  if (picture.ok) {
    renderRows(picture.data.rows, area, skip, buffer);
  } else if (skip === 0) {
    say(buffer, area, 0, picture.error, quiet);
  }
}

export function embedName(attach: AttachState, src: string, fallback: string): string {
  const id = src.startsWith("file:") ? src.slice(5) : null;
  const file = id === null ? null : attach.file(id);
  return file === null ? fallback : file.name;
}

function paintBlock(attach: AttachState, text: string, first: number, area0: Rect, buffer: Buffer, theme: Theme): void {
  const embed = embedsIn(text)[0];
  if (embed === undefined) {
    return;
  }
  const quiet = style({ fg: theme.muted, bg: theme.bg });
  const block = attach.sizer.block(embed, area0.width);
  const src = sourceKey(embed.src);
  const info = attach.infoOf(src);
  const whole = area0;
  const area: Rect = { ...area0, width: Math.min(block.cols, area0.width) };
  const at = (index: number): number | null => {
    const row = index - first;
    return row >= 0 && row < area.height ? row : null;
  };
  if (info !== null && !info.ok) {
    const row = at(0);
    if (row !== null) {
      say(buffer, area, row, info.error, quiet);
    }
    return;
  }
  const pdf = info !== null && info.data.t === "pdf" ? info.data.pdf : null;
  const page = pdf === null ? null : shownPage(attach, embed, src, pageCount(pdf));
  if (block.picture > first) {
    const key = { ...attach.key(src, block.cols, block.picture), page: page ?? 0 };
    const shown: Rect = { ...area, height: Math.min(block.picture - first, area.height) };
    drawPicture(attach, key, shown, first, buffer, quiet);
  }
  const kind = embedKind(embed);
  const text0 = style({ fg: theme.text, bg: theme.bg });
  if (kind === "pdf" && pdf !== null && block.picture > 0) {
    const p = page ?? 1;
    const name = embedName(attach, src, coreEmbedName(embed));
    const beside: Rect = { ...whole, x: whole.x + block.cols + 2, width: Math.max(0, whole.width - (block.cols + 2)) };
    const lines = [`${name} \u00b7 page ${String(p)} of ${String(pageCount(pdf))}`, PDF_PICTURE_HINT];
    lines.forEach((line, index) => {
      const row = at(index);
      if (row !== null && beside.width > 4) {
        say(buffer, beside, row, line, index === 0 ? text0 : quiet);
      }
    });
  } else if (kind === "video") {
    const row = at(block.picture);
    if (row !== null) {
      say(buffer, area, row, VIDEO_HINT, quiet);
    }
  } else if (kind === "pdf" && pdf !== null) {
    const pages = pageCount(pdf);
    const p = page ?? 1;
    const row0 = at(0);
    if (row0 !== null) {
      say(buffer, area, row0, `page ${String(p)} of ${String(pages)} \u00b7 ${PDF_HINT}`, quiet);
    }
    const body = pdf.pages[p - 1] ?? "";
    const inner: Rect = { ...area, x: area.x + Math.min(2, area.width), width: Math.max(0, area.width - 2) };
    const lines = wrapped(body, inner.width);
    for (let index = 1; index < block.rows; index++) {
      const row = at(index);
      if (row === null) {
        continue;
      }
      buffer.setStringn(area.x, area.y + row, "\u2502", 1, style({ fg: theme.border, bg: theme.bg }));
      const line = lines[index - 1];
      if (line !== undefined) {
        say(buffer, inner, row, line[1], text0);
      }
    }
  } else if (kind === "pdf") {
    const row = at(0);
    if (row !== null) {
      say(buffer, area, row, READING_PDF, quiet);
    }
  }
}

function card(attach: AttachState, line: string, used: number, y: number, buffer: Buffer, text: Rect, theme: Theme): void {
  const embed = embedsIn(line)[0];
  if (embed === undefined) {
    return;
  }
  const info = attach.infoOf(sourceKey(embed.src));
  if (attach.graphics !== "off" || info === null) {
    return;
  }
  let note: string;
  if (!info.ok) {
    note = ` \u00b7 ${info.error}`;
  } else if (info.data.t === "image") {
    note = ` \u00b7 ${String(info.data.width)}\u00d7${String(info.data.height)}`;
  } else if (info.data.t === "pdf") {
    note = ` \u00b7 pdf \u00b7 ${String(pageCount(info.data.pdf))} pages`;
  } else {
    note = " \u00b7 video";
  }
  const width = text.width;
  if (used < width) {
    buffer.setStringn(text.x + used, text.y + y, fit(note, width - used), width - used, bg(fg(style(), theme.muted), theme.bg));
  }
}

export function paint(attach: AttachState, open: Open, view: View, buffer: Buffer, text: Rect, theme: Theme): void {
  let y = 0;
  while (y < view.rows.length && y < text.height) {
    const row = view.rows[y];
    if (row === undefined) {
      break;
    }
    const first = viewRowEmbed(row);
    if (first === null) {
      if (row.row === 0 && viewRowSegs(row).some((s) => s.glyph !== null && s.glyph.t === "embed")) {
        card(attach, lineText(open, row.line), row.layout.rowWidth(0), y, buffer, text, theme);
      }
      y += 1;
      continue;
    }
    let count = 1;
    for (;;) {
      const next = view.rows[y + count];
      if (next === undefined || next.line !== row.line || viewRowEmbed(next) === null) {
        break;
      }
      count += 1;
    }
    const height = Math.min(count, text.height - y);
    paintBlock(attach, lineText(open, row.line), first, { ...text, y: text.y + y, height }, buffer, theme);
    y += count;
  }
}

export function press(app: App, button: MouseButton, y: number, openLine: (app: App, text: string) => Command[] | null): Command[] | null {
  const open = app.note;
  if (open === null) {
    return null;
  }
  const reading = open.editor.mode() === "reading";
  const row = open.editor.view().rows[y];
  if (row === undefined) {
    return null;
  }
  const onBlock = viewRowEmbed(row) !== null;
  const text = lineText(open, row.line);
  const embed = embedsIn(text)[0] ?? null;
  if (button === "left") {
    const opens = onBlock || (reading && (embed !== null || fileLinks(text).length > 0));
    return opens ? openLine(app, text) : null;
  }
  if (button === "right") {
    if (embed === null || !onBlock || embedKind(embed) !== "image") {
      return null;
    }
    return [{ t: "files", request: { t: "copyImage", src: sourceKey(embed.src) } }];
  }
  return null;
}
