//! Scripted runs of the real `App`: keys, mouse, paste and resize go in, and the tests assert on
//! state, screen and the requests sent to the store (plan §5). The clock is paused and the data
//! dir is a fresh temp dir.
//!
//! One file per `desktop/e2e` spec it mirrors, plus the ones only a terminal has. A phase that
//! adds a flow adds a file and a `mod` line here.

#[path = "../support/mod.rs"]
mod support;

mod event_loop;
mod explorer;
mod list_tab;
mod mouse;
mod note_select_all;
mod notes_core;
