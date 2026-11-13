//! Commands of the settings screen and of sync.

use super::CommandSpec;
use crate::app::App;
use crate::event::Command;
use crate::screens::settings;

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "settings.open", title: "settings", run: settings::open },
    CommandSpec { id: "settings.close", title: "close settings", run: settings::close },
    CommandSpec { id: "settings.next", title: "next setting", run: |app| settings::step(app, 1) },
    CommandSpec { id: "settings.previous", title: "previous setting", run: |app| settings::step(app, -1) },
    CommandSpec { id: "settings.activate", title: "press the selected setting", run: settings::activate },
    CommandSpec { id: "settings.erase", title: "erase in the selected field", run: settings::erase },
    CommandSpec { id: "sync.now", title: "sync now", run: sync_now },
];

/// The pill's click (`syncNow`): a run in flight serves the request.
fn sync_now(app: &mut App) -> Vec<Command> {
    app.sync.sync_now()
}
