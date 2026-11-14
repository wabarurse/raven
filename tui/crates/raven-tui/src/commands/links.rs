//! Commands of phase 6: the inline title (E13), links (K2, K3), folding (E12) and tables (E14).

use super::CommandSpec;
use crate::screens::complete;
use crate::screens::note::{self, Fold};
use crate::screens::title::{self, Key};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "complete.next", title: "completion: next", run: |app| complete::step(app, 1) },
    CommandSpec { id: "complete.prev", title: "completion: previous", run: |app| complete::step(app, -1) },
    CommandSpec {
        id: "complete.page_down",
        title: "completion: page down",
        run: |app| complete::page(app, true),
    },
    CommandSpec {
        id: "complete.page_up",
        title: "completion: page up",
        run: |app| complete::page(app, false),
    },
    CommandSpec { id: "complete.accept", title: "completion: accept", run: complete::accept },
    CommandSpec { id: "complete.close", title: "completion: close", run: complete::close },
    CommandSpec { id: "note.rename", title: "rename note", run: title::rename },
    CommandSpec { id: "editor.fold", title: "fold", run: |app| note::fold(app, Fold::Here) },
    CommandSpec { id: "editor.unfold", title: "unfold", run: |app| note::fold(app, Fold::Open) },
    CommandSpec { id: "editor.fold_all", title: "fold all", run: |app| note::fold(app, Fold::All) },
    CommandSpec { id: "editor.unfold_all", title: "unfold all", run: |app| note::fold(app, Fold::OpenAll) },
    CommandSpec { id: "title.commit", title: "leave the title", run: title::commit },
    CommandSpec { id: "title.cancel", title: "keep the old title", run: title::cancel },
    CommandSpec { id: "title.left", title: "title: left", run: |app| title::key(app, Key::Left) },
    CommandSpec { id: "title.right", title: "title: right", run: |app| title::key(app, Key::Right) },
    CommandSpec { id: "title.home", title: "title: start", run: |app| title::key(app, Key::Home) },
    CommandSpec { id: "title.end", title: "title: end", run: |app| title::key(app, Key::End) },
    CommandSpec { id: "title.erase", title: "title: erase", run: |app| title::key(app, Key::Backspace) },
    CommandSpec { id: "title.delete", title: "title: delete", run: |app| title::key(app, Key::Delete) },
    CommandSpec { id: "title.undo", title: "title: undo", run: |app| title::key(app, Key::Undo) },
    CommandSpec { id: "title.redo", title: "title: redo", run: |app| title::key(app, Key::Redo) },
    CommandSpec {
        id: "title.select_all",
        title: "title: select all",
        run: |app| title::key(app, Key::SelectAll),
    },
];
