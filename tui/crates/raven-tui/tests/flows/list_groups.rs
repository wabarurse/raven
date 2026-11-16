//! The notes list's date groups (owner 2026-11-16: "the note grouping doesnt work, they should
//! also be collapsible"). The owner's list showed "yesterday / today / yesterday / last week": the
//! list held its order while a note was open (v1 X9), and a header was drawn wherever the group
//! changed between neighbours, so notes edited meanwhile split a group in two. Now each group
//! comes once, newest first, as `groupByDate` folds `NotesList.svelte`'s rows (a bookmark leads
//! its group), by local time; and groups fold: `za` / `zc` / `zo`, `zM` / `zR`, Enter on a
//! folded header, a click on any header.

use crossterm::event::KeyCode;
use raven_tui::screens::list::Line;

use crate::support::Harness;

const CARET_OPEN: &str = "\u{f0d7}";
const CARET_FOLDED: &str = "\u{f0da}";

/// Eastern time (UTC−5): the harness's wall clock is 2025-11-13T02:13:20Z, Wednesday
/// 2025-11-12 21:13 there — so "today" and "yesterday" disagree with the UTC dates.
fn eastern(harness: &mut Harness) {
    harness.app.shell.clock.zone = |_| -5 * 3600 * 1000;
}

fn set_time(harness: &mut Harness, title: &str, iso: &str, bookmarked: bool) {
    let id =
        harness.store.list_notes().expect("notes").into_iter().find(|n| n.title == title).expect(title).id;
    harness
        .store
        .connection()
        .execute(
            "UPDATE notes SET updated_at = ?1, is_pinned = ?2 WHERE id = ?3",
            (iso, i64::from(bookmarked), id.as_str()),
        )
        .expect("dated");
}

/// The headers of the list, top to bottom, as `label count`.
fn headers(harness: &Harness) -> Vec<String> {
    harness
        .app
        .list
        .lines
        .iter()
        .filter_map(|line| match line {
            Line::Group { label, count, .. } => Some(format!("{label} {count}")),
            Line::Row(_) => None,
        })
        .collect()
}

/// The titles under each header, in order.
fn rows(harness: &Harness) -> Vec<String> {
    (0..harness.app.list.rows.len())
        .map(|row| harness.app.listed(row).map_or("<header>".to_owned(), |note| note.title.clone()))
        .collect()
}

fn owners_list() -> Harness {
    let notes = [
        ("orca harness", ""),
        ("agent notes attributes", ""),
        ("securing my digital life", ""),
        ("raven", ""),
        ("shopping list", ""),
        ("lily pad walk ideas", ""),
    ];
    let mut harness = Harness::with_notes(100, 30, &notes);
    eastern(&mut harness);
    // As the list was when the owner opened a note: agent and orca not yet edited today.
    set_time(&mut harness, "orca harness", "2025-11-03T16:53:23.655Z", false);
    set_time(&mut harness, "agent notes attributes", "2025-11-04T21:16:17.727Z", false);
    // 21:53 the evening before, local; already "today" in UTC.
    set_time(&mut harness, "securing my digital life", "2025-11-12T02:53:21.781Z", false);
    set_time(&mut harness, "raven", "2025-11-12T00:22:35.691Z", false);
    // Monday evening local (this week); Sunday evening local (last week), bookmarked.
    set_time(&mut harness, "shopping list", "2025-11-11T03:58:24.668Z", false);
    set_time(&mut harness, "lily pad walk ideas", "2025-11-10T00:04:14.736Z", true);
    harness.reload();
    harness
}

#[test]
fn each_group_comes_once_newest_first_even_when_the_list_is_held() {
    let mut harness = owners_list();
    // A note opened and closed: the list holds its order from now on (v1 X9).
    harness.open("securing my digital life");
    harness.vim("Q");
    // Meanwhile (another device, another window): agent and orca were written today, 12:52 and
    // 20:00 local — orca's UTC date is already tomorrow's.
    set_time(&mut harness, "agent notes attributes", "2025-11-12T17:52:39.724Z", false);
    set_time(&mut harness, "orca harness", "2025-11-13T01:00:17.517Z", false);
    harness.reload();
    assert_eq!(
        headers(&harness),
        ["today 2", "yesterday 2", "this week 1", "last week 1", "november 0"]
            .iter()
            .take(4)
            .map(|s| (*s).to_owned())
            .collect::<Vec<_>>(),
        "{}",
        harness.screen()
    );
    let titles = rows(&harness);
    let at =
        |title: &str| titles.iter().position(|t| t == title).unwrap_or_else(|| panic!("{title}: {titles:?}"));
    // Inside a group the held order stays; the groups are newest first.
    assert!(at("orca harness") < at("securing my digital life"), "{titles:?}");
    assert!(at("agent notes attributes") < at("raven"), "{titles:?}");
    assert!(at("raven") < at("shopping list") && at("shopping list") < at("lily pad walk ideas"));
    let screen = harness.screen();
    for label in ["today", "yesterday"] {
        assert_eq!(screen.matches(&format!("{CARET_OPEN} {label}  ")).count(), 1, "{label} once:\n{screen}");
    }
}

#[test]
fn a_bookmark_leads_its_group_and_local_midnight_decides_the_day() {
    let mut harness = owners_list();
    set_time(&mut harness, "raven", "2025-11-12T04:59:00.000Z", true);
    set_time(&mut harness, "securing my digital life", "2025-11-12T05:01:00.000Z", false);
    harness.reload();
    let titles = rows(&harness);
    // 23:59 local on the 11th is yesterday; 00:01 local on the 12th is today. The bookmark
    // (raven) leads yesterday's group although it is not the newest note in the list.
    assert_eq!(headers(&harness)[0], "today 1", "{}", harness.screen());
    assert_eq!(titles[0], "securing my digital life");
    assert_eq!(headers(&harness)[1], "yesterday 1");
    assert_eq!(titles[1], "raven");
}

#[test]
fn groups_fold_by_key_by_enter_and_by_click_and_the_list_skips_their_rows() {
    let mut harness = owners_list();
    harness.key(KeyCode::Char('g'));
    harness.key(KeyCode::Char('g'));
    let first_group = harness.app.list.lines.iter().find_map(|line| match line {
        Line::Group { label, .. } => Some(label.clone()),
        Line::Row(_) => None,
    });
    // `za` on a row folds its group; the selection is on the folded header.
    harness.vim("za");
    let screen = harness.screen();
    let header = first_group.expect("a group");
    assert!(screen.contains(&format!("{CARET_FOLDED} {header}  ")), "{screen}");
    assert!(raven_tui::screens::list::is_header(&harness.app, harness.app.list.selected));
    assert!(
        matches!(harness.settings.last(), Some((key, value)) if *key == "twozero.tui.listFolds" && value.as_array().is_some_and(|keys| keys.len() == 1))
    );
    // `j` goes over the folded group to the next group's first note; `k` back onto the header.
    harness.vim("j");
    assert!(harness.app.listed(harness.app.list.selected).is_some());
    harness.vim("k");
    assert!(raven_tui::screens::list::is_header(&harness.app, harness.app.list.selected));
    // Enter on the folded header unfolds it.
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains(&format!("{CARET_OPEN} {header}  ")));
    assert_eq!(harness.app.list.folded.len(), 0);
    // `zc` / `zo`; `zM` folds every group, `zR` opens them all.
    harness.vim("zc");
    assert_eq!(harness.app.list.folded.len(), 1);
    harness.vim("zo");
    assert_eq!(harness.app.list.folded.len(), 0);
    harness.vim("zM");
    let groups = headers(&harness).len();
    assert_eq!(harness.app.list.folded.len(), groups);
    assert_eq!(harness.app.list.rows.len(), groups, "every group is its header alone");
    // `/` shows matches inside folded groups, and the folds come back when it is cleared.
    harness.key(KeyCode::Char('/'));
    for c in "raven".chars() {
        harness.key(KeyCode::Char(c));
    }
    assert!(rows(&harness).contains(&"raven".to_owned()), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.list.rows.len(), groups);
    harness.vim("zR");
    assert_eq!(harness.app.list.folded.len(), 0);
    // A click on a header folds it, another unfolds it.
    let (x, y) = harness.cell_of("yesterday  ");
    harness.click(x, y);
    assert!(harness.screen().contains(&format!("{CARET_FOLDED} yesterday  ")), "{}", harness.screen());
    let (x, y) = harness.cell_of("yesterday  ");
    harness.click(x, y);
    assert!(harness.screen().contains(&format!("{CARET_OPEN} yesterday  ")), "{}", harness.screen());
}

#[test]
fn folds_come_back_from_state_json() {
    let mut harness = owners_list();
    let saved = serde_json::json!(["yesterday"]);
    raven_tui::screens::list::restore_folds(&mut harness.app, Some(&saved));
    assert!(harness.screen().contains(&format!("{CARET_FOLDED} yesterday  2 notes")), "{}", harness.screen());
    assert!(!rows(&harness).contains(&"raven".to_owned()));
}
