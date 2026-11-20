import { expect, test } from "bun:test";
import { App } from "../../src/app/app";
import { charKey, namedKey } from "../../src/app/keys";
import type { Note } from "../../src/core/knowledge";
import { screenText } from "../../src/view/screen";
import { Frame } from "../../src/view/frame";
import { Theme } from "../../src/view/theme";

function note(id: string, title: string, content: string): Note {
  return { id, title, content, isBookmarked: false, isPublic: false, createdAt: "2026-11-14T10:00:00.000Z", updatedAt: "2026-11-14T10:00:00.000Z" };
}

function draw(app: App): string {
  const frame = new Frame({ x: 0, y: 0, width: app.size[0], height: app.size[1] });
  app.view(frame);
  return screenText(frame.buffer);
}

test("the list shows notes and enter opens the editor", () => {
  const app = new App(Theme.truecolor(), [80, 20]);
  app.update({ t: "store", event: { t: "notes", notes: [note("a", "Alpha", "hello world"), note("b", "Beta", "")] } }, 1000);
  const list = draw(app);
  expect(list).toContain("raven");
  expect(list).toContain("Alpha");
  app.update({ t: "key", key: namedKey("enter") }, 1100);
  const editor = draw(app);
  expect(editor).toContain("hello world");
  expect(editor).toContain("NORMAL");
  app.update({ t: "key", key: charKey("i") }, 1200);
  app.update({ t: "key", key: charKey("X") }, 1300);
  expect(app.note?.editor.text()).toBe("Xhello world");
  expect(draw(app)).toContain("INSERT");
});
