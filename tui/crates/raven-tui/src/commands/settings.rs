//! Commands of settings and of sync. `settings.edit` is `:settings` until V3's command row
//! names it: the runtime leaves the alternate screen, runs the editor on settings.toml, comes
//! back and reloads (`crate::settings::reload`).

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "settings.edit", title: "edit settings.toml", run: |_| vec![Command::EditSettings] },
    CommandSpec { id: "sync.now", title: "sync now", run: sync_now },
];

/// The pill's click (`syncNow`): a run in flight serves the request.
fn sync_now(app: &mut App) -> Vec<Command> {
    app.sync.sync_now()
}
