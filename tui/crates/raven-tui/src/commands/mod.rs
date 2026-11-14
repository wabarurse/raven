//! The command registry: everything the app can be told to do, by id.
//!
//! The key map names commands by id, and so will the spotlight's command list and the menus of
//! later phases. A phase that adds commands adds a file with its own `COMMANDS` next to this
//! one and lists it in [`TABLES`].

mod app;
mod attach;
mod editor;
mod explorer;
mod graph;
mod hnotes;
mod links;
mod notes;
mod preview;
mod refine;
mod settings;
mod share;
mod workspace;

use crate::app::App;
use crate::event::Command;

pub struct CommandSpec {
    /// `area.verb`, stable: key maps and saved settings refer to it.
    pub id: &'static str,
    /// As a menu or the command list shows it (lowercase, like the desktop's chrome).
    pub title: &'static str,
    /// Runs on the UI thread and does no IO: it changes `App` and returns what must happen outside.
    pub run: fn(&mut App) -> Vec<Command>,
}

const TABLES: &[&[CommandSpec]] = &[
    app::COMMANDS,
    notes::COMMANDS,
    explorer::COMMANDS,
    editor::COMMANDS,
    preview::COMMANDS,
    settings::COMMANDS,
    refine::COMMANDS,
    workspace::COMMANDS,
    graph::COMMANDS,
    links::COMMANDS,
    attach::COMMANDS,
    share::COMMANDS,
    hnotes::COMMANDS,
];

pub fn all() -> impl Iterator<Item = &'static CommandSpec> {
    TABLES.iter().flat_map(|table| table.iter())
}

pub fn find(id: &str) -> Option<&'static CommandSpec> {
    all().find(|command| command.id == id)
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use super::*;

    #[test]
    fn ids_are_unique_and_named_area_dot_verb() {
        let mut seen = HashSet::new();
        for command in all() {
            assert!(seen.insert(command.id), "{} is registered twice", command.id);
            let (area, verb) = command.id.split_once('.').expect("area.verb");
            assert!(!area.is_empty() && !verb.is_empty(), "{}", command.id);
            assert_eq!(command.title, command.title.to_lowercase(), "{}: chrome is lowercase", command.id);
        }
    }
}
