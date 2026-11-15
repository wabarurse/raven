//! Keys of settings and of sync. There is no settings screen any more (v2 V1): F2 opens
//! `~/.raven/settings.toml` in `$VISUAL` / `$EDITOR` / `vi`, as `:settings` will (V3).

use crossterm::event::KeyCode;

use super::Context::Global;
use super::Target::Command;
use super::{Binding, Chord};

pub const BINDINGS: &[Binding] = &[
    Binding::new(Global, Chord::key(KeyCode::F(2)), Command("settings.edit")),
    Binding::new(Global, Chord::key(KeyCode::F(5)), Command("sync.now")),
];
