//! Scripted runs of the real `App`: keys, mouse, paste and resize go in, and the tests assert on
//! state, screen and the requests sent to the store (plan §5). The clock is paused and the data
//! dir is a fresh temp dir.
//!
//! One file per `desktop/e2e` spec it mirrors, plus the ones only a terminal has. A phase that
//! adds a flow adds a file and a `mod` line here.

#[path = "../support/mod.rs"]
mod support;

mod api_token;
mod app_link_paste;
mod attachments;
mod event_loop;
mod explorer;
mod explorer_sections;
mod export_pdf_newlines;
mod folding;
mod google_connect;
mod graph;
mod graph_disconnected_groups;
mod graph_names;
mod graph_subgraph_link;
mod heading_links;
mod hnotes;
mod inline_title;
mod knowledge_index;
mod legacy_wiki_links;
mod linear_link_paste;
mod list_bullet_style;
mod list_hanging_indent;
mod list_tab;
mod live_preview;
mod markdown_link;
mod mouse;
mod note_bookmark;
mod note_embeds;
mod note_images;
mod note_public_link;
mod note_refine;
mod note_select_all;
mod notes_core;
mod picture_rows;
mod quick_switcher;
mod reading_selection;
mod scroll_areas;
mod settings;
mod shell_chrome;
mod spotlight;
mod sync;
mod tab_drag_split;
mod table_navigation;
mod tables;
mod task_checkbox;
mod undo_redo;
mod video_attachments;
mod wiki_link;
mod workspace_tabs;
mod wrapped_line_cursor;
