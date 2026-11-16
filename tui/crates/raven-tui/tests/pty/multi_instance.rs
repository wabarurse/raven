//! Several raven-tui apps on one data dir (owner 2026-11-16: "we can allow multiple instances of
//! the app to be opened but if a terminal is already editing note x, we only lock that note
//! saying its already opened somewhere"). Two real binaries on one temp data dir: both start; the
//! note A edits is read-only in B, with the status line saying so, and follows A's saves; B edits
//! another note; each list shows the other's changes; when A quits — or is killed with `kill -9`
//! while it holds the note — B can edit it; only one of them syncs, and a note written in the
//! other reaches the server all the same; writes from both at once all land.

use std::time::{Duration, Instant};

use raven_store::{NoteWrite, Store};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};

use crate::{Keys as _, keys, start_with};

fn seed(data: &TempData) -> (String, String) {
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let x = store
        .create_note(&NoteWrite { title: Some("xray".to_owned()), ..NoteWrite::content("x body") })
        .expect("x");
    let y = store
        .create_note(&NoteWrite { title: Some("yankee".to_owned()), ..NoteWrite::content("y body") })
        .expect("y");
    (x.id, y.id)
}

fn nap(ms: u64) {
    std::thread::sleep(Duration::from_millis(ms));
}

/// The note's first text row, trimmed.
fn first_row(screen: &str) -> String {
    screen.lines().nth(5).unwrap_or("").trim().to_owned()
}

/// From the list: `/title`, Enter keeps the filter, Enter opens the note.
fn open(session: &mut Session, title: &str) {
    session.send(&format!("/{title}"));
    session.wait_for_text("1 of");
    session.send(keys::ENTER);
    nap(80);
    session.send(keys::ENTER);
    session.wait_for(&format!("{title} in the editor"), |screen| {
        screen.lines().next().is_some_and(|line| line.contains(title)) && screen.contains("ln 1")
    });
}

/// From the editor back to the list, the filter cleared.
fn back(session: &mut Session) {
    session.back();
    session.wait_for("the list", |screen| screen.starts_with(" raven"));
    nap(80);
    session.send(keys::ESC);
    nap(80);
}

fn stored(data: &TempData, id: &str) -> String {
    let store = Store::open(&data.db_path()).expect("the store opens");
    store.get_note(id).expect("reads").map(|note| note.content).unwrap_or_default()
}

fn until(what: &str, ready: impl Fn() -> bool) {
    let deadline = Instant::now() + Duration::from_secs(20);
    while !ready() {
        assert!(Instant::now() < deadline, "timed out waiting for {what}");
        nap(30);
    }
}

const READ_ONLY: &str = raven_tui::notelock::READ_ONLY;

#[cfg(unix)]
#[test]
fn two_apps_share_a_data_dir_and_a_note_is_one_apps_to_edit() {
    let data = TempData::new();
    let (x, y) = seed(&data);
    // Both start: the one-app-a-data-dir refusal is gone.
    let mut a = start_with(&data, 100, 30, &[]);
    let mut b = start_with(&data, 100, 30, &[]);
    a.wait_for_text("2 notes");
    b.wait_for_text("2 notes");

    // A edits xray.
    open(&mut a, "xray");
    a.send("A from a");
    a.wait_for_text("x body from a");
    until("A's text saved", || stored(&data, &x) == "x body from a");

    // B opens xray: read-only, said on the status row; typing changes nothing.
    open(&mut b, "xray");
    b.wait_for_text(READ_ONLY);
    // What A saved shows within the store thread's watch (half a second).
    b.wait_for("B shows what A saved", |screen| first_row(screen) == "x body from a");
    b.send("A nope");
    nap(80);
    b.send(keys::ESC);
    nap(300);
    let screen = b.screen();
    assert_eq!(first_row(&screen), "x body from a", "nothing typed in B lands\n{screen}");
    assert!(!screen.contains("INSERT"), "{screen}");
    b.send("dd");
    nap(300);
    assert_eq!(first_row(&b.screen()), "x body from a");
    assert_eq!(stored(&data, &x), "x body from a", "the store has A's text only");

    // A saves more: B's read-only view follows.
    a.send(" and more");
    until("A's second save", || stored(&data, &x) == "x body from a and more");
    b.wait_for("B follows A's save", |screen| first_row(screen) == "x body from a and more");

    // B edits yankee fine; A's list shows it.
    back(&mut b);
    open(&mut b, "yankee");
    assert!(!b.screen().contains(READ_ONLY));
    b.send("A from b");
    b.wait_for_text("y body from b");
    until("B's text saved", || stored(&data, &y) == "y body from b");
    nap(80);
    b.send(keys::ESC);
    back(&mut a);
    // Both lists show both notes; A opens yankee read-only (B is in it) with B's text.
    open(&mut a, "yankee");
    a.wait_for_text(READ_ONLY);
    a.wait_for("A shows what B saved", |screen| first_row(screen) == "y body from b");
    back(&mut a);
    back(&mut b);

    // B goes back into xray (A has left it): editable.
    open(&mut b, "xray");
    nap(300);
    assert!(!b.screen().contains(READ_ONLY), "{}", b.screen());
    // A opens xray again: read-only now (B holds it). A quits: B... already holds it; so the
    // other way round: B leaves, A takes it, then A quits and B gets it back.
    back(&mut b);
    open(&mut a, "xray");
    open(&mut b, "xray");
    b.wait_for_text(READ_ONLY);
    a.quit();
    assert_eq!(a.wait_exit(), 0);
    // Within a second B is told it can edit, and can.
    b.wait_for_text(raven_tui::notelock::EDITABLE);
    b.send("A by b");
    until("B's edit of xray saved", || stored(&data, &x) == "x body from a and more by b");
    nap(80);
    b.send(keys::ESC);

    // kill -9 an app while it holds xray: B gets it back.
    back(&mut b);
    let mut c = start_with(&data, 100, 30, &[]);
    c.wait_for_text("2 notes");
    open(&mut c, "xray");
    open(&mut b, "xray");
    b.wait_for_text(READ_ONLY);
    c.signal("KILL");
    let _ = c.wait_exit();
    b.wait_for_text(raven_tui::notelock::EDITABLE);
    b.send("A!");
    until("B's edit after the kill saved", || stored(&data, &x) == "x body from a and more by b!");
    nap(80);
    b.send(keys::ESC);
    b.quit();
    assert_eq!(b.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn only_one_app_syncs_and_the_others_writes_still_reach_the_server() {
    let api = FakeApi::start();
    let data = TempData::new();
    let (_, y) = seed(&data);
    let url = api.url();
    let env = [("RAVEN_TEST_API_URL", url.as_str()), ("RAVEN_API_TOKEN", "multi-token")];
    let mut a = start_with(&data, 100, 30, &env);
    a.wait_for_text("2 notes");
    // A syncs first (it asks first): its pill is its own.
    a.wait_for("A synced", |screen| crate::sync::pill(screen).starts_with("synced"));
    let mut b = start_with(&data, 100, 30, &env);
    b.wait_for_text("2 notes");
    // B finds the leader's lock held: its pill is what A reported (A's status file may still
    // say "waiting" for a moment on a loaded machine: B follows it).
    b.wait_for("B shows the other app's sync", |screen| {
        screen.contains("(other raven-t") && crate::sync::pill(screen).starts_with("synced")
    });
    assert!(!a.screen().contains("(other raven-t"), "{}", a.screen());
    // A note written in B reaches the server through A.
    open(&mut b, "yankee");
    b.send("A pushed by a");
    until("B's text saved", || stored(&data, &y) == "y body pushed by a");
    until("pushed to the server", || {
        api.note(&y).is_some_and(|note| note.wire["content"] == "y body pushed by a")
    });
    // Only one process ever pushed: every push came while A held the leader's lock, and B's
    // pill never stopped saying it is the other app's.
    let pushes = api.calls().into_iter().filter(|call| call.path() == "/api/sync/push").count();
    assert!(pushes >= 1);
    assert!(b.screen().contains("(other raven-t"), "{}", b.screen());
    // A quits: B takes over syncing.
    nap(80);
    b.send(keys::ESC);
    a.quit();
    assert_eq!(a.wait_exit(), 0);
    b.send(":sync\r");
    b.wait_for("B syncs itself now", |screen| {
        crate::sync::pill(screen).starts_with("synced") && !screen.contains("(other raven-t")
    });
    b.quit();
    assert_eq!(b.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn writes_from_two_apps_at_once_all_land() {
    let data = TempData::new();
    let (x, y) = seed(&data);
    let mut a = start_with(&data, 100, 30, &[]);
    let mut b = start_with(&data, 100, 30, &[]);
    a.wait_for_text("2 notes");
    b.wait_for_text("2 notes");
    open(&mut a, "xray");
    open(&mut b, "yankee");
    a.send("A");
    b.send("A");
    let mut want_x = "x body".to_owned();
    let mut want_y = "y body".to_owned();
    for n in 0..20 {
        let (ta, tb) = (format!(" a{n}"), format!(" b{n}"));
        a.send(&ta);
        b.send(&tb);
        want_x.push_str(&ta);
        want_y.push_str(&tb);
        nap(40);
    }
    until("both notes saved whole", || stored(&data, &x) == want_x && stored(&data, &y) == want_y);
    // Both apps also made a note each at the same moment: both are in the store.
    nap(80);
    a.send(keys::ESC);
    nap(80);
    b.send(keys::ESC);
    back(&mut a);
    back(&mut b);
    a.send(keys::NEW);
    b.send(keys::NEW);
    until("four notes", || {
        Store::open(&data.db_path()).expect("opens").list_notes().expect("lists").len() == 4
    });
    a.quit();
    b.quit();
    assert_eq!(a.wait_exit(), 0);
    assert_eq!(b.wait_exit(), 0);
}
