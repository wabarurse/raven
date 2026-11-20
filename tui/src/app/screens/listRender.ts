import { plural } from "../../core/dateGroups";
import { glyph } from "../../core/icons";
import { strWidth } from "../../core/text";
import { hnoteLabel } from "../../net/remote";
import { addMod, bg, BOLD, fg, right, style, type Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import { block, fit } from "../../view/widgets";
import type { App } from "../app";
import { wall } from "../shell/state";
import { rowsArea } from "./list";
import { shownTitle } from "./listActions";
import { emptyText, header, hnoteMark, SELECTED_MARK, TAGS_COLUMN, TAGS_FROM_WIDTH, when } from "./listView";

export function render(app: App, frame: Frame, area: Rect): void {
  const theme = app.theme;
  const base = style({ fg: theme.text, bg: theme.bg });
  const quiet = fg(base, theme.muted);
  block(frame.buffer, area, base);
  if (area.width < 8 || area.height < 3) {
    return;
  }
  const list = rowsArea(area);
  const count = app.list.rows.length;
  app.list.reveal(list.height);
  const buffer = frame.buffer;
  header(app, area, frame);
  buffer.setString(area.x, area.y + 1, "─".repeat(area.width), fg(base, theme.border));
  if (count === 0) {
    const [text, s] = emptyText(app);
    text.slice(0, Math.max(0, list.height - 1)).forEach((line, row) => {
      buffer.setStringn(list.x + 2, list.y + 1 + row, line, list.width - 3, row === 0 ? s : quiet);
    });
    return;
  }
  const nowMs = wall(app.shell.clock, app.now);
  const zone = app.shell.clock.zone;
  const tagsShown = area.width >= TAGS_FROM_WIDTH && app.list.mode !== "hnotes";
  const end = Math.min(app.list.offset + list.height, app.list.lineCount());
  for (let line = app.list.offset; line < end; line++) {
    const y = list.y + (line - app.list.offset);
    const l = app.list.line(line);
    if (l === null) {
      continue;
    }
    if (l.t === "group") {
      const selected = l.folded && app.list.lineOf(app.list.selected) === line;
      const s = selected ? bg(quiet, theme.hover) : quiet;
      if (selected) {
        buffer.setStyle({ ...list, y, height: 1 }, s);
        buffer.setString(list.x, y, SELECTED_MARK, fg(s, theme.accent));
      }
      buffer.setString(list.x + 1, y, glyph(l.folded ? "folded" : "unfolded"), fg(s, theme.muted));
      buffer.setString(list.x + 3, y, fit(l.label, Math.max(0, list.width - 5)), addMod(s, BOLD));
      const n = plural(l.count, "note");
      const x = list.x + 3 + strWidth(l.label) + 2;
      if (x + strWidth(n) < right(list)) {
        buffer.setString(x, y, n, s);
      }
      continue;
    }
    const index = l.row;
    const at = app.list.rows[index];
    if (at === undefined) {
      continue;
    }
    const selected = index === app.list.selected;
    const s = selected ? bg(base, theme.hover) : base;
    buffer.setStyle({ ...list, y, height: 1 }, s);
    if (selected) {
      buffer.setString(list.x, y, SELECTED_MARK, fg(s, theme.accent));
    }
    let title: string;
    let updated: string;
    let extra = "";
    let tags: string[] = [];
    if (app.list.mode === "hnotes") {
      const h = app.hnotes.listed()[at];
      if (h === undefined) {
        continue;
      }
      const pages = app.hnotes.pages.get(h.id);
      if (pages !== undefined && pages.ok) {
        extra = pages.data.length === 1 ? "1 page" : `${pages.data.length} pages`;
      }
      title = h.isPinned ? `${glyph("bookmark")} ${hnoteMark()} ${hnoteLabel(h)}` : `${hnoteMark()} ${hnoteLabel(h)}`;
      updated = h.updatedAt;
    } else {
      const source = app.list.mode === "trash" ? app.shell.trash : app.notes;
      const note = source[at];
      if (note === undefined) {
        continue;
      }
      if (tagsShown) {
        tags = app.index.metadata(note.id)?.tags ?? [];
      }
      title = app.list.mode === "notes" && note.isBookmarked ? `${glyph("bookmark")} ${shownTitle(note.title)}` : shownTitle(note.title);
      updated = note.updatedAt;
    }
    const time = when(updated, nowMs, zone);
    const rightText = extra === "" ? time : `${extra}   ${time}`;
    const rightX = Math.max(0, right(list) - (strWidth(rightText) + 1));
    buffer.setString(rightX, y, rightText, fg(s, theme.muted));
    const titleEnd = tagsShown ? list.x + TAGS_COLUMN - 2 : Math.max(0, rightX - 2);
    const room = Math.max(0, titleEnd - (list.x + 2));
    buffer.setString(list.x + 2, y, fit(title, room), selected ? addMod(s, BOLD) : s);
    if (tagsShown && tags.length > 0) {
      const text = tags.map((t) => `#${t}`).join(" ");
      const tagRoom = Math.max(0, rightX - (list.x + TAGS_COLUMN + 2));
      buffer.setString(list.x + TAGS_COLUMN, y, fit(text, tagRoom), fg(s, theme.accent));
    }
  }
}
