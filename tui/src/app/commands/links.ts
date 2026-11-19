import * as complete from "../screens/complete";
import { fold } from "../screens/note";
import * as title from "../screens/title";
import { spec, type CommandSpec } from "./core";

export const LINK_COMMANDS: readonly CommandSpec[] = [
  spec("complete.next", "completion: next", (app) => complete.step(app, 1)),
  spec("complete.prev", "completion: previous", (app) => complete.step(app, -1)),
  spec("complete.page_down", "completion: page down", (app) => complete.page(app, true)),
  spec("complete.page_up", "completion: page up", (app) => complete.page(app, false)),
  spec("complete.accept", "completion: accept", complete.accept),
  spec("complete.close", "completion: close", complete.close),
  spec("note.rename", "rename note", title.rename),
  spec("editor.fold", "fold", (app) => fold(app, "here")),
  spec("editor.unfold", "unfold", (app) => fold(app, "open")),
  spec("editor.fold_all", "fold all", (app) => fold(app, "all")),
  spec("editor.unfold_all", "unfold all", (app) => fold(app, "openAll")),
  spec("title.commit", "leave the title", title.commit),
  spec("title.cancel", "keep the old title", title.cancel),
  spec("title.left", "title: left", (app) => title.key(app, "left")),
  spec("title.right", "title: right", (app) => title.key(app, "right")),
  spec("title.home", "title: start", (app) => title.key(app, "home")),
  spec("title.end", "title: end", (app) => title.key(app, "end")),
  spec("title.erase", "title: erase", (app) => title.key(app, "backspace")),
  spec("title.delete", "title: delete", (app) => title.key(app, "delete")),
  spec("title.undo", "title: undo", (app) => title.key(app, "undo")),
  spec("title.redo", "title: redo", (app) => title.key(app, "redo")),
  spec("title.select_all", "title: select all", (app) => title.key(app, "selectAll")),
];
