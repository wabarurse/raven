//! raven-tui: the desktop app, in a terminal. This library is the whole app; `main.rs` only
//! parses the command line. Plan: `.claude/plans/2026-11-13-raven-tui.md`.
//!
//! - [`app`]: the state, `update` (no IO) and `view`.
//! - [`keymap`], [`commands`], [`screens`]: the three registries later phases add files to.
//! - [`runtime`]: the event loop and the threads around it; [`terminal`]: set-up and restore.
//! - [`shell`]: the workspace around the note (phase 5): tabs, the split pane, popups, toasts.
//! - [`index_worker`]: the thread that keeps the knowledge index and answers searches.
//! - [`graph`]: the graph tab (phase 7): the force simulation and its thread, the canvas, the pane.
//! - [`attach`]: attachments and images (phase 8): the files thread, pictures, the viewer.
//! - [`remote`], [`hnotes`], [`links`], [`share`] (phase 9): the server-held data (handwritten
//!   notes, `/api/links`) on the remote thread, and the public link.
//! - [`settings`]: `~/.raven/settings.toml` as the app uses it (v2 V1): the environment applied,
//!   and what a save changes.

pub mod app;
pub mod attach;
pub mod browser;
pub mod cli;
pub mod clipboard;
pub mod commands;
pub mod event;
pub mod export;
pub mod export_worker;
pub mod graph;
pub mod headings;
pub mod hnotes;
pub mod index_worker;
pub mod keymap;
pub mod links;
pub mod notelock;
pub mod refine;
pub mod refine_worker;
pub mod remote;
pub mod remote_worker;
pub mod runtime;
pub mod screens;
pub mod self_test;
pub mod settings;
pub mod settings_cli;
pub mod share;
pub mod shell;
pub mod store_worker;
pub mod sync;
pub mod sync_worker;
pub mod terminal;
pub mod theme;
pub mod vim_editor;

pub use app::App;
pub use event::{Command, Event, StoreEvent, StoreRequest, SyncEvent, SyncRequest};
