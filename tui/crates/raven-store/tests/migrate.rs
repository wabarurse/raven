//! The move from the v1 data dir into `~/.raven` (v2 plan §4, §7 V1 acceptance), on a fixture
//! v1 dir: a database whose `-wal` holds rows never checkpointed, blobs, settings.json, the api
//! token, an Anthropic key and the dev files. Every case runs in its own temp dir; nothing here
//! looks at the real home directory.

use std::path::{Path, PathBuf};

use raven_store::migrate::{self, Outcome, Step};
use raven_store::settings::{self, Settings};
use raven_store::{State, StoreError};
use raven_testkit::legacy::{self, Legacy};

struct Case {
    _dir: tempfile::TempDir,
    legacy: Legacy,
    base: PathBuf,
    /// The v1 dir's files before anything ran.
    before: std::collections::BTreeMap<String, Vec<u8>>,
    /// The rows the v1 database holds (its `-wal` included), read from a copy.
    expected: Vec<(String, Vec<Vec<String>>)>,
    expected_dev: Vec<(String, Vec<Vec<String>>)>,
}

const TABLES: [&str; 3] = ["notes", "files", "sync_state"];

fn case() -> Case {
    let dir = tempfile::tempdir().expect("temp dir");
    let support = dir.path().join("Library/Application Support");
    let legacy = legacy::build(&support.join("com.twozero.tui"));
    let before = legacy::snapshot(&legacy.dir);
    let table_rows = |db: &str| -> Vec<(String, Vec<Vec<String>>)> {
        TABLES.iter().map(|table| ((*table).to_owned(), legacy::rows(&legacy.dir.join(db), table))).collect()
    };
    let expected = table_rows("twozero.db");
    let expected_dev = table_rows("twozero-dev.db");
    let base = dir.path().join(".raven");
    Case { _dir: dir, legacy, base, before, expected, expected_dev }
}

fn no_hook() -> impl FnMut(Step) -> std::io::Result<()> {
    |_| Ok(())
}

fn crash_at(at: Step) -> impl FnMut(Step) -> std::io::Result<()> {
    move |step| if step == at { Err(std::io::Error::other("killed")) } else { Ok(()) }
}

/// Where the v1 dir went.
fn kept_as(case: &Case) -> PathBuf {
    let parent = case.legacy.dir.parent().expect("a parent");
    let mut found: Vec<_> = std::fs::read_dir(parent)
        .expect("lists")
        .flatten()
        .map(|entry| entry.path())
        .filter(|path| {
            path.file_name()
                .is_some_and(|name| name.to_string_lossy().starts_with("com.twozero.tui.migrated-"))
        })
        .collect();
    assert_eq!(found.len(), 1, "exactly one renamed v1 dir: {found:?}");
    found.remove(0)
}

fn mode(path: &Path) -> Option<u32> {
    raven_store::fsx::mode(path)
}

/// Everything the acceptance asks of a finished move.
fn assert_moved(case: &Case) {
    let base = &case.base;
    assert!(!case.legacy.dir.exists(), "the v1 dir was renamed");
    let kept = kept_as(case);
    assert_eq!(legacy::snapshot(&kept), case.before, "the v1 dir's files are exactly as they were");
    assert!(!base.join(".migrated-from").exists(), "the marker is gone once the move is done");

    // Identical notes, files and sync cursor (the `-wal` rows included); unpushed rows stay dirty.
    for (table, rows) in &case.expected {
        assert_eq!(&legacy::rows(&base.join("raven.db"), table), rows, "{table}");
    }
    for (table, rows) in &case.expected_dev {
        assert_eq!(&legacy::rows(&base.join("dev/raven.db"), table), rows, "dev {table}");
    }
    let notes = &case.expected[0].1;
    assert_eq!(notes.len(), case.legacy.notes, "the fixture's -wal rows are counted");
    let in_wal = notes.iter().filter(|row| row.iter().any(|cell| cell.contains("only in the wal"))).count();
    assert_eq!(in_wal, case.legacy.notes_in_wal);
    let cursor = &case.expected[2].1;
    assert!(
        cursor.iter().any(|row| row[0].contains("revision_cursor") && row[1].contains(legacy::CURSOR)),
        "{cursor:?}"
    );

    // Blobs moved (linked), byte for byte.
    for (rel, bytes) in &case.legacy.blobs {
        let rel = rel.replacen("blobs-dev/", "dev/blobs/", 1);
        assert_eq!(&std::fs::read(base.join(&rel)).expect("the blob is there"), bytes, "{rel}");
    }

    // The server and token in settings.toml, the Anthropic key nowhere.
    let toml = std::fs::read_to_string(base.join("settings.toml")).expect("settings.toml");
    let parsed: Settings = settings::parse(&toml).expect("parses").settings;
    assert_eq!(parsed.server_url, legacy::SERVER);
    assert_eq!(parsed.api_token.expose(), legacy::TOKEN);
    assert_eq!(parsed.display.images, "blocks", "v1's images choice");
    assert_eq!((parsed.graph.tags, parsed.graph.attachments, parsed.graph.orphans), (false, true, false));
    assert_eq!(
        toml.lines().count(),
        settings::TEMPLATE.lines().count(),
        "the template's lines, comments kept"
    );
    let dev =
        settings::parse(&std::fs::read_to_string(base.join("dev/settings.toml")).expect("dev settings"))
            .expect("parses")
            .settings;
    assert_eq!((dev.server_url.as_str(), dev.api_token.expose()), (legacy::DEV_SERVER, legacy::DEV_TOKEN));
    for (rel, bytes) in legacy::snapshot(base) {
        let text = String::from_utf8_lossy(&bytes);
        assert!(!text.contains(legacy::ANTHROPIC_KEY), "{rel} holds the anthropic key");
        assert!(!rel.contains("anthropic"), "{rel}");
    }

    // What raven remembers by itself, without the dropped layout keys.
    let state = State::load(&base.join("state.json")).expect("state.json");
    assert!(state.get("twozero.notes.positions").is_some());
    assert!(state.get("twozero.tui.graphics").is_some());
    assert!(state.get("twozero.graph.settings").is_some(), "the v1 graph still reads it until V7");
    for dropped in [
        "twozero.notes.workspace",
        "twozero.notes.filesWidth",
        "twozero.notes.sort",
        "twozero.notes.modes",
        "twozero.server",
        "twozero.tui.images",
    ] {
        assert!(state.get(dropped).is_none(), "{dropped} was carried over");
    }

    // Owner only.
    for dir in [base.clone(), base.join("blobs"), base.join("dev")] {
        assert_eq!(mode(&dir), Some(0o700), "{}", dir.display());
    }
    for file in ["settings.toml", "state.json", "raven.db", "dev/settings.toml", "dev/raven.db"] {
        assert_eq!(mode(&base.join(file)), Some(0o600), "{file}");
    }
    // No staging dir is left.
    let parent = base.parent().expect("a parent");
    let staging = std::fs::read_dir(parent)
        .expect("lists")
        .flatten()
        .filter(|entry| entry.file_name().to_string_lossy().contains(".migrating-"))
        .count();
    assert_eq!(staging, 0, "a staging dir was left");
}

#[test]
fn the_v1_dir_moves_whole_and_is_kept_renamed() {
    let case = case();
    // The fixture is what it claims: three notes are only in the -wal.
    let without = legacy::notes_without_wal(&case.legacy.dir.join("twozero.db"));
    assert_eq!(without, 12, "the fixture's -wal does not hold unflushed rows");
    let outcome = migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("migrates");
    let Outcome::Migrated(report) = outcome else { panic!("{outcome:?}") };
    assert_eq!(report.counts.map(|counts| counts.notes), Some(15));
    assert_eq!(report.dev_counts.map(|counts| counts.notes), Some(3));
    assert_eq!(report.blobs, 2);
    assert!(report.line().contains("15 notes, 1 files"), "{}", report.line());
    assert!(report.notes.iter().any(|note| note.contains("openai_api_key")), "{:?}", report.notes);
    assert_moved(&case);
    // Once is enough: the next start finds nothing to do.
    assert_eq!(
        migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("runs"),
        Outcome::NotNeeded
    );
}

/// The matrix: a crash after each step leaves the v1 dir exactly as it was, and the next start
/// completes the move.
#[test]
fn a_crash_at_any_step_leaves_the_v1_dir_intact_and_the_next_start_completes() {
    for step in Step::ALL {
        let case = case();
        let error = migrate::migrate(&case.legacy.dir, &case.base, &mut crash_at(step)).expect_err("crashed");
        // What the owner is told matches where it stopped.
        if step == Step::Committed {
            assert!(matches!(error, StoreError::MigrationUnfinished(_)), "{step:?}: {error}");
            assert!(error.to_string().starts_with("the notes are in ~/.raven now"), "{error}");
        } else {
            assert!(matches!(error, StoreError::Migration(_)), "{step:?}: {error}");
            assert!(error.to_string().contains("the old folder was not changed"), "{error}");
        }
        if step == Step::Committed {
            // The staging dir became ~/.raven; the v1 dir is not renamed yet, and untouched.
            assert!(case.base.join("raven.db").exists());
            assert_eq!(legacy::snapshot(&case.legacy.dir), case.before, "{step:?}");
            let outcome = migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("finishes");
            assert!(matches!(outcome, Outcome::Finished(_)), "{step:?}: {outcome:?}");
        } else {
            assert_eq!(legacy::snapshot(&case.legacy.dir), case.before, "{step:?}: the v1 dir changed");
            assert!(!case.base.exists(), "{step:?}: ~/.raven exists before the commit");
            let outcome = migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("completes");
            assert!(matches!(outcome, Outcome::Migrated(_)), "{step:?}: {outcome:?}");
        }
        assert_moved(&case);
    }
}

#[test]
fn a_v1_app_still_running_refuses_the_move() {
    let case = case();
    let lock =
        std::fs::OpenOptions::new().write(true).open(case.legacy.dir.join("lock")).expect("the lock file");
    lock.try_lock().expect("the v1 app holds it");
    let error = migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect_err("refused");
    assert!(matches!(error, StoreError::LegacyInUse(_)));
    assert!(error.to_string().starts_with("raven-tui is still running from the old folder"), "{error}");
    assert!(!case.base.exists());
    drop(lock);
    assert_eq!(legacy::snapshot(&case.legacy.dir), case.before);
    assert!(matches!(
        migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()),
        Ok(Outcome::Migrated(_))
    ));
    assert_moved(&case);
}

/// A `~/.raven` that exists without a database (made by hand) takes the move in; what the owner
/// already put there wins.
#[test]
fn an_existing_dot_raven_without_a_database_takes_the_move_in() {
    let case = case();
    std::fs::create_dir_all(&case.base).expect("~/.raven");
    std::fs::write(case.base.join("notes.txt"), "mine").expect("a file of the owner's");
    let outcome = migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("migrates");
    assert!(matches!(outcome, Outcome::Migrated(_)));
    assert_eq!(std::fs::read_to_string(case.base.join("notes.txt")).expect("kept"), "mine");
    for (table, rows) in &case.expected {
        assert_eq!(&legacy::rows(&case.base.join("raven.db"), table), rows, "{table}");
    }
}

/// A WAL left without its `-shm` (a crash can leave that) still comes across whole.
#[test]
fn a_wal_without_its_shm_still_comes_across() {
    let case = case();
    std::fs::remove_file(case.legacy.dir.join("twozero.db-shm")).expect("no -shm");
    let before = legacy::snapshot(&case.legacy.dir);
    migrate::migrate(&case.legacy.dir, &case.base, &mut no_hook()).expect("migrates");
    assert_eq!(legacy::snapshot(&kept_as(&case)), before);
    for (table, rows) in &case.expected {
        assert_eq!(&legacy::rows(&case.base.join("raven.db"), table), rows, "{table}");
    }
}

#[test]
fn nothing_happens_without_a_v1_dir_or_with_a_database_already_there() {
    let dir = tempfile::tempdir().expect("temp dir");
    let (legacy_dir, base) = (dir.path().join("old"), dir.path().join(".raven"));
    assert_eq!(migrate::migrate(&legacy_dir, &base, &mut no_hook()).expect("runs"), Outcome::NotNeeded);
    assert!(!base.exists(), "nothing was created");
    legacy::build(&legacy_dir);
    std::fs::create_dir_all(&base).expect("~/.raven");
    std::fs::write(base.join("raven.db"), "").expect("a database");
    let before = legacy::snapshot(&legacy_dir);
    assert_eq!(migrate::migrate(&legacy_dir, &base, &mut no_hook()).expect("runs"), Outcome::NotNeeded);
    assert_eq!(legacy::snapshot(&legacy_dir), before, "a v1 dir next to a live ~/.raven is left alone");
}

/// A dev run (`IS_DEV=true`, `make tui`) never moves the owner's real notes, nor writes outside
/// `dev/`: the next normal start does the move.
#[test]
fn a_dev_run_never_moves_anything() {
    let case = case();
    let env =
        raven_store::RunEnv { is_dev: true, legacy_dir: Some(case.legacy.dir.clone()), ..Default::default() };
    let outcome = migrate::migrate_if_needed(&env, &case.base, &mut no_hook()).expect("runs");
    assert_eq!(outcome, Outcome::NotNeeded);
    assert_eq!(legacy::snapshot(&case.legacy.dir), case.before);
    assert!(!case.base.exists());
    // A dev run then makes ~/.raven/dev/; the normal start after it still moves everything.
    std::fs::create_dir_all(case.base.join("dev")).expect("dev/");
    let env = raven_store::RunEnv { is_dev: false, ..env };
    let outcome = migrate::migrate_if_needed(&env, &case.base, &mut no_hook()).expect("runs");
    assert!(matches!(outcome, Outcome::Migrated(_)), "{outcome:?}");
    for (table, rows) in &case.expected {
        assert_eq!(&legacy::rows(&case.base.join("raven.db"), table), rows, "{table}");
    }
}

/// The owner's real v1 folder: a 4 KB `twozero.db` and a 1.2 MB `-wal` that was never
/// checkpointed, so the schema and every note live in the log, and no `-shm`.
#[test]
fn a_database_that_lives_almost_entirely_in_its_wal_arrives_complete() {
    let dir = tempfile::tempdir().expect("temp dir");
    let old = dir.path().join("com.twozero.tui");
    let fixture = legacy::build_wal_only(&old, 400);
    let db_len = std::fs::metadata(old.join("twozero.db")).expect("db").len();
    let wal_len = std::fs::metadata(old.join("twozero.db-wal")).expect("wal").len();
    assert_eq!(db_len, 4096, "the main file is the header page only");
    assert!(wal_len > 1_000_000, "{wal_len} bytes of -wal");
    assert!(!old.join("twozero.db-shm").exists());
    assert_eq!(legacy::notes_without_wal(&old.join("twozero.db")), 0, "nothing is in the main file");
    let before = legacy::snapshot(&old);
    let expected: Vec<_> = TABLES.iter().map(|table| legacy::rows(&old.join("twozero.db"), table)).collect();
    assert_eq!(expected[0].len(), fixture.notes);

    let base = dir.path().join(".raven");
    let outcome = migrate::migrate(&old, &base, &mut no_hook()).expect("migrates");
    let Outcome::Migrated(report) = outcome else { panic!("{outcome:?}") };
    assert_eq!(report.counts.map(|counts| counts.notes), Some(400));
    for (table, rows) in TABLES.iter().zip(&expected) {
        assert_eq!(&legacy::rows(&base.join("raven.db"), table), rows, "{table}");
    }
    let kept = std::fs::read_dir(dir.path())
        .expect("lists")
        .flatten()
        .map(|entry| entry.path())
        .find(|path| path.to_string_lossy().contains(".migrated-"))
        .expect("the v1 folder, renamed");
    assert_eq!(legacy::snapshot(&kept), before, "byte for byte");
}

/// Two starts at the same moment: one moves, the other finds nothing left to do (or is told the
/// v1 folder is in use); either way no marker is left and every row arrives.
#[test]
fn two_starts_at_once_move_the_folder_once() {
    for _ in 0..12 {
        let case = case();
        let (old, base) = (case.legacy.dir.clone(), case.base.clone());
        let threads: Vec<_> = (0..2)
            .map(|_| {
                let (old, base) = (old.clone(), base.clone());
                std::thread::spawn(move || migrate::migrate(&old, &base, &mut |_| Ok(())))
            })
            .collect();
        let outcomes: Vec<_> = threads.into_iter().map(|thread| thread.join().expect("joins")).collect();
        let moved = outcomes.iter().filter(|outcome| matches!(outcome, Ok(Outcome::Migrated(_)))).count();
        assert!(moved <= 1, "{outcomes:?}");
        for outcome in &outcomes {
            assert!(
                matches!(
                    outcome,
                    Ok(Outcome::Migrated(_) | Outcome::NotNeeded) | Err(StoreError::LegacyInUse(_))
                ),
                "{outcome:?}"
            );
        }
        if moved == 0 {
            // Both refused each other: the next start moves it.
            migrate::migrate(&old, &base, &mut no_hook()).expect("migrates");
        }
        assert_moved(&case);
    }
}
