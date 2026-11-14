//! Sync as the person at the terminal sees it: the pill in the explorer's footer
//! (`SyncStatus.svelte`), a run 1.5 s after the last local write and every 30 s, F5 or a press
//! on the pill for one now, and what another device wrote arriving in the list. The engine's
//! own cases (`sync.test.ts`) are in `raven-net/tests/sync.rs`; these drive it through the app.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_testkit::FakeApi;
use serde_json::json;

use crate::support::{Env, Harness};

fn remote(id: &str, title: &str, content: &str, at: &str) -> serde_json::Value {
    json!({ "id": id, "title": title, "content": content, "isPinned": false, "isDeleted": false, "createdAt": at, "updatedAt": at })
}

fn server_titles(api: &FakeApi) -> Vec<String> {
    api.notes().iter().filter(|note| !note.is_deleted()).map(|note| note.title().to_owned()).collect()
}

fn dirty(harness: &Harness) -> usize {
    raven_net::count_pending(&harness.store).expect("the queue is read")
}

#[test]
fn a_note_written_here_reaches_the_server_after_the_debounce() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::pinned(&api));
    assert_eq!(harness.pill(), "synced · just now");
    assert_eq!(api.pushes().len(), 0);

    harness.key(KeyCode::Char('+'));
    harness.type_text("buy oat milk");
    harness.advance(800);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("buy oat milk"));
    // A transient state shows only once it has lasted half a second.
    harness.advance(500);
    assert_eq!(harness.pill(), "waiting to sync");
    assert_eq!(server_titles(&api), [] as [&str; 0]);
    harness.advance(1000);
    assert_eq!(server_titles(&api), ["new note (1)"]);
    assert_eq!(api.notes()[0].content(), "buy oat milk");
    assert_eq!(harness.pill(), "synced · just now");
    assert_eq!(dirty(&harness), 0);

    // Typing on keeps one push per pause, not one per key.
    let before = api.pushes().len();
    harness.type_text(" and bread");
    harness.advance(800 + 1500);
    assert_eq!(api.pushes().len(), before + 1);
    assert_eq!(api.notes()[0].content(), "buy oat milk and bread");
}

#[test]
fn a_note_from_another_device_arrives_with_the_periodic_pull_or_on_sync_now() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("mine", "local")]);
    harness.connect(&Env::pinned(&api));
    assert_eq!(server_titles(&api), ["mine"], "the first run uploads what this device already had");

    api.seed(remote("remote-1", "from the phone", "hello", "2026-09-14T09:00:00.000Z"));
    assert_eq!(harness.titles(), ["mine"]);
    harness.advance(30_000);
    assert!(harness.titles().contains(&"from the phone".to_owned()), "{:?}", harness.titles());
    assert!(harness.screen().contains("from the phone"));

    api.seed(remote("remote-2", "from the laptop", "hi", "2026-09-14T10:00:00.000Z"));
    harness.key(KeyCode::F(5));
    assert!(harness.screen().contains("from the laptop"));

    // A press on the pill is "sync now" too.
    api.seed(remote("remote-3", "from the tablet", "hey", "2026-09-14T11:00:00.000Z"));
    let (column, row) = harness.cell_of("synced");
    harness.click(column, row);
    assert!(harness.screen().contains("from the tablet"), "{}", harness.screen());
    assert_eq!(dirty(&harness), 0);
}

#[test]
fn a_server_that_cannot_be_reached_keeps_the_note_here_and_a_later_run_uploads_it() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::pinned(&api));
    api.set_down(true);

    harness.key(KeyCode::Char('+'));
    harness.type_text("written offline");
    harness.advance(800 + 1500);
    assert_eq!(harness.pill(), "saved locally · retry sync");
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("written offline"));
    assert_eq!(dirty(&harness), 1);
    assert_eq!(server_titles(&api), [] as [&str; 0]);

    // It is still there after a restart, and still queued.
    let mut harness = harness.relaunch();
    harness.connect(&Env::pinned(&api));
    assert_eq!(harness.pill(), "saved locally · retry sync");
    assert_eq!(dirty(&harness), 1);

    api.set_down(false);
    harness.key(KeyCode::F(5));
    assert_eq!(harness.pill(), "synced · just now");
    assert_eq!(server_titles(&api), ["new note (1)"]);
    assert_eq!(dirty(&harness), 0);
}

#[test]
fn the_pill_says_how_long_ago_the_last_sync_was() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::pinned(&api));
    assert_eq!(harness.pill(), "synced · just now");
    // The periodic runs fail from here on; the last good one ages.
    api.set_down(true);
    harness.advance(30_000);
    assert_eq!(harness.pill(), "saved locally · retry sync");
    api.set_down(false);
    harness.advance(30_000);
    assert_eq!(harness.pill(), "synced · just now");
}

#[test]
fn text_edited_on_two_devices_is_kept_twice_and_the_copy_shows_in_the_list() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("plan", "draft")]);
    harness.connect(&Env::pinned(&api));
    let id = api.notes()[0].id().to_owned();
    let synced_at = api.notes()[0].updated_at().to_owned();

    // The other device rewrites the note, later than anything this one will write.
    let mut theirs = remote(&id, "plan", "their rewrite", "2030-01-01T00:00:00.000Z");
    theirs["createdAt"] = json!(synced_at);
    api.seed(theirs);
    // This device edits its copy of the old text before it hears about that.
    harness.open("plan");
    harness.type_text("my edit ");
    harness.advance(800 + 1500);

    // Neither text is lost: the server's wins the note, this device's is kept as a copy.
    let titles = harness.titles();
    assert_eq!(titles.len(), 2, "{titles:?}");
    let copy =
        titles.iter().find(|title| title.contains("(conflict copy")).expect("a conflict copy is listed");
    assert!(copy.starts_with("plan (conflict copy "), "{copy}");
    assert_eq!(harness.stored("plan").as_deref(), Some("their rewrite"));
    assert_eq!(harness.stored(copy).as_deref(), Some("my edit draft"));
    assert!(harness.screen().contains("plan (conflict copy"));
    // The open note shows the text that won.
    assert_eq!(harness.text(), "their rewrite");
    assert_eq!(api.note(&id).map(|note| note.content().to_owned()).as_deref(), Some("their rewrite"));

    // The copy is an ordinary note waiting for the next run, which uploads it.
    assert_eq!(dirty(&harness), 1);
    assert_eq!(harness.pill(), "waiting to sync");
    harness.advance(30_000);
    assert_eq!(server_titles(&api), ["plan".to_owned(), copy.clone()]);
    assert_eq!(dirty(&harness), 0);
    assert_eq!(harness.pill(), "synced · just now");
}

#[test]
fn a_note_deleted_on_another_device_leaves_the_list() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("keep", "a"), ("drop", "b")]);
    harness.connect(&Env::pinned(&api));
    let dropped = api.notes().into_iter().find(|note| note.title() == "drop").expect("it was uploaded");
    let mut tombstone = remote(dropped.id(), "drop", "b", "2030-01-01T00:00:00.000Z");
    tombstone["isDeleted"] = json!(true);
    api.seed(tombstone);

    harness.key(KeyCode::F(5));
    assert_eq!(harness.titles(), ["keep"]);
    assert!(!harness.screen().contains("drop"));
    assert_eq!(dirty(&harness), 0);
}

/// Review item 6. The text typed since the last autosave (up to 800 ms of it) is in no store
/// when the note's deletion arrives; it is kept the way the engine keeps an edit that lost to a
/// deletion: as a "(conflict copy …)", an ordinary new note.
#[test]
fn text_typed_into_a_note_as_its_deletion_arrives_is_kept_as_a_conflict_copy() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("keep", "a"), ("plan", "milk")]);
    harness.connect(&Env::pinned(&api));
    let plan = api.notes().into_iter().find(|note| note.title() == "plan").expect("it was uploaded");
    harness.open("plan");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);

    // Another device deletes the note; this one types into it 300 ms before the pull.
    let mut tombstone = remote(plan.id(), "plan", "milk", "2030-01-01T00:00:00.000Z");
    tombstone["isDeleted"] = json!(true);
    api.seed(tombstone);
    harness.advance(29_700);
    harness.type_text(" and eggs");
    assert_eq!(harness.stored("plan").as_deref(), Some("milk"), "the autosave has not run yet");
    harness.advance(300);

    // The deleted note is gone from the list; what was typed is not.
    let titles = harness.titles();
    assert!(!titles.contains(&"plan".to_owned()), "{titles:?}");
    let copy = titles.iter().find(|title| title.starts_with("plan (conflict copy ")).cloned();
    let copy = copy.unwrap_or_else(|| panic!("the typed text was dropped: {titles:?}"));
    assert_eq!(harness.stored(&copy).as_deref(), Some("milk and eggs"));
    // It is the note that is open now, with a sentence saying why, and typing carries on in it.
    assert_eq!(harness.text(), "milk and eggs");
    assert!(harness.screen().contains("deleted on another device"), "{}", harness.screen());
    harness.type_text("!");
    harness.advance(800);
    assert_eq!(harness.stored(&copy).as_deref(), Some("milk and eggs!"));

    // The copy is uploaded as a new note; the deletion stands and nothing else changed.
    harness.advance(30_000);
    assert_eq!(server_titles(&api), ["keep".to_owned(), copy.clone()]);
    assert!(api.note(plan.id()).expect("still held").is_deleted());
    assert_eq!(
        api.notes().iter().find(|note| note.title() == copy).expect("uploaded").content(),
        "milk and eggs!"
    );
    assert_eq!(dirty(&harness), 0);
    assert_eq!(harness.titles().len(), 2, "one copy, not one per snapshot");
}

/// A note that is open with nothing unsaved in it closes as before, and leaves no copy.
#[test]
fn an_open_note_with_nothing_unsaved_closes_without_a_copy_when_it_is_deleted_elsewhere() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("keep", "a"), ("plan", "milk")]);
    harness.connect(&Env::pinned(&api));
    let plan = api.notes().into_iter().find(|note| note.title() == "plan").expect("it was uploaded");
    harness.open("plan");
    let mut tombstone = remote(plan.id(), "plan", "milk", "2030-01-01T00:00:00.000Z");
    tombstone["isDeleted"] = json!(true);
    api.seed(tombstone);

    harness.key(KeyCode::F(5));
    assert_eq!(harness.titles(), ["keep"]);
    assert!(harness.screen().contains("no file is open"), "{}", harness.screen());
    assert_eq!(dirty(&harness), 0);
    assert_eq!(server_titles(&api), ["keep"]);
}

#[test]
fn nothing_is_sent_and_no_pill_is_drawn_until_sync_is_started() {
    let mut harness = Harness::with_notes(100, 30, &[("mine", "local")]);
    harness.key(KeyCode::F(5));
    harness.advance(60_000);
    assert_eq!(harness.sync_sent, []);
    assert_eq!(harness.pill(), "");
}

/// P11 (P5 left it open): the pane WITHOUT the keyboard. Leaving the split pane saves its
/// note; if that note's deletion is pulled while the save is still on its way to the store,
/// the text typed there is kept as a conflict copy too, and the split pane shows the copy.
#[test]
fn text_saved_from_the_split_pane_as_its_deletion_arrives_is_kept_as_a_conflict_copy() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(140, 30, &[("keep", "a"), ("plan", "milk")]);
    harness.connect(&Env::pinned(&api));
    let plan = api.notes().into_iter().find(|note| note.title() == "plan").expect("it was uploaded");
    harness.open("keep");
    harness.alt('m');
    harness.choose("split right");
    assert_eq!(harness.split_note().as_deref(), Some("plan"));

    // Typing in the split pane, then the keyboard goes back to the main pane: the split's text
    // is sent to the store, and the store has not answered yet.
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" and eggs");
    harness.hold_saves();
    harness.key(KeyCode::F(6));
    harness.key(KeyCode::F(6));
    assert!(!harness.app.shell.in_split, "the keyboard is in the main pane");
    assert_eq!(harness.stored("plan").as_deref(), Some("milk"), "the save is on its way");

    // Another device deletes the note; the pull lands before the save.
    let mut tombstone = remote(plan.id(), "plan", "milk", "2030-01-01T00:00:00.000Z");
    tombstone["isDeleted"] = json!(true);
    api.seed(tombstone);
    harness.advance(30_000);
    harness.answer_saves();

    let titles = harness.titles();
    assert!(!titles.contains(&"plan".to_owned()), "{titles:?}");
    let copy = titles.iter().find(|title| title.starts_with("plan (conflict copy ")).cloned();
    let copy = copy.unwrap_or_else(|| panic!("the text typed in the split pane was dropped: {titles:?}"));
    assert_eq!(harness.stored(&copy).as_deref(), Some("milk and eggs"));
    // The split pane shows the copy; the main pane and its keyboard stay where they were.
    assert_eq!(harness.split_note().as_deref(), Some(copy.as_str()));
    assert!(!harness.app.shell.in_split);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("keep"));
    let other = harness.app.shell.other.as_ref().expect("the split pane's editor");
    assert_eq!(other.editor.text(), "milk and eggs");

    // The copy is uploaded as a new note; the deletion stands.
    harness.advance(30_000);
    assert!(server_titles(&api).contains(&copy), "{:?}", server_titles(&api));
    assert!(api.note(plan.id()).expect("still held").is_deleted());
    assert_eq!(harness.titles().iter().filter(|title| title.contains("conflict copy")).count(), 1);
}

/// The same with the keyboard in the split pane and the main pane's note deleted: the copy
/// opens as a tab in the main pane, the way the focused pane's copy does.
#[test]
fn text_saved_from_the_main_pane_while_the_split_has_the_keyboard_is_kept_too() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(140, 30, &[("keep", "a"), ("plan", "milk")]);
    harness.connect(&Env::pinned(&api));
    let plan = api.notes().into_iter().find(|note| note.title() == "plan").expect("it was uploaded");
    harness.open("plan");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" and eggs");
    harness.alt('m');
    harness.choose("split right");
    assert_eq!(harness.split_note().as_deref(), Some("keep"));
    harness.hold_saves();
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split, "the keyboard is in the split pane");
    assert_eq!(harness.stored("plan").as_deref(), Some("milk"), "the save is on its way");

    let mut tombstone = remote(plan.id(), "plan", "milk", "2030-01-01T00:00:00.000Z");
    tombstone["isDeleted"] = json!(true);
    api.seed(tombstone);
    harness.advance(30_000);
    harness.answer_saves();

    let titles = harness.titles();
    let copy = titles.iter().find(|title| title.starts_with("plan (conflict copy ")).cloned();
    let copy = copy.unwrap_or_else(|| panic!("the text typed in the main pane was dropped: {titles:?}"));
    assert_eq!(harness.stored(&copy).as_deref(), Some("milk and eggs"));
    assert_eq!(harness.active_tab().as_deref(), Some(copy.as_str()), "the copy is the main pane's tab");
    assert_eq!(harness.titles().iter().filter(|title| title.contains("conflict copy")).count(), 1);
}
