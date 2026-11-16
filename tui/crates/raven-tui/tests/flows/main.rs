//! Scripted runs of the real `App`: keys, mouse, paste and resize go in, and the tests assert on
//! state, screen and the requests sent to the store (plan §5). The clock is paused and the data
//! dir is a fresh temp dir.
//!
//! One file per `desktop/e2e` spec it mirrors, plus the ones only a terminal has. A phase that
//! adds a flow adds a file and a `mod` line here.

#[path = "../support/mod.rs"]
mod support;

mod app_link_paste;
mod attachments;
mod bottom_room;
mod copy;
mod editor_vim;
mod event_loop;
mod export_pdf_newlines;
mod folding;
mod graph;
mod graph_disconnected_groups;
mod graph_names;
mod heading_links;
mod hnotes;
mod inline_title;
mod knowledge_index;
mod legacy_wiki_links;
mod linear_link_paste;
mod list_bullet_style;
mod list_groups;
mod list_hanging_indent;
mod list_page;
mod list_tab;
mod live_preview;
mod markdown_link;
mod mouse;
mod note_embeds;
mod note_images;
mod note_public_link;
mod note_refine;
mod note_select_all;
mod notes_core;
mod picture_rows;
mod scroll_areas;
mod settings_toml;
mod sync;
mod table_navigation;
mod tables;
mod task_checkbox;
mod undo_redo;
mod video_attachments;
mod viewer_pages;
mod wiki_link;
mod wrapped_line_cursor;
