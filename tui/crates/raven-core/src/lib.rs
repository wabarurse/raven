//! Pure logic for raven-tui: no IO, no async, no terminal. The same rule the TypeScript engines
//! follow ("platform-agnostic, no framework imports"), enforced here by the crate boundary:
//! nothing in this crate can reach a socket, a file or the screen.

pub mod app_links;
pub mod attachments;
pub mod date_groups;
pub mod editor;
pub mod export;
pub mod graph;
pub mod icons;
pub mod ident;
pub mod knowledge;
pub mod refine;
pub mod share_links;
pub mod tables;
#[cfg(test)]
mod testing;
pub mod text;
pub mod time;
pub mod titles;
pub mod types;
pub mod vim;
pub mod workspace;

pub use types::Note;
