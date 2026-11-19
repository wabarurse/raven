//! The move from the v1 data dir into `~/.raven` (v2 plan §4 "Migration", D3). First launch
//! only: when `~/.raven/raven.db` does not exist and the v1 dir does.
//!
//! 1. take the v1 dir's `lock` / `lock-dev` (a v1 app still running refuses the move);
//! 2. build everything in `~/.raven.migrating-<pid>/`: the database is copied (its `-wal`
//!    included — the v1 files are copied raw, the copy is opened, and SQLite's backup API writes
//!    `raven.db` from it), checked with `PRAGMA integrity_check` and by comparing the row counts
//!    of `notes`, `files`, `sync_state` and the `sync_state` rows themselves (the sync cursor);
//!    `blobs/` is hard-linked file by file (copied across volumes);
//! 3. `settings.json`'s server and the `api-token` file become `server_url` / `api_token` in
//!    `settings.toml`; the graph's switches go to `[graph]`; what raven remembers by itself goes
//!    to `state.json`; tabs, widths, sorts and modes are dropped; the Anthropic key is not
//!    carried over;
//! 4. the same for the dev files into `dev/`;
//! 5. the staging dir is renamed to `~/.raven` (atomic), then the v1 dir to
//!    `com.twozero.tui.migrated-<date>` — kept, never deleted by raven.
//!
//! Nothing in the v1 dir is written, moved or opened by SQLite before step 5: a crash (or a
//! kill) at any point before it leaves the v1 dir as it was, and the next start discards the
//! staging dir and begins again. A crash between the two renames of step 5 is finished by the
//! next start (the marker file names the v1 dir it came from).

use std::path::{Path, PathBuf};

use rusqlite::Connection;
use serde_json::Value;

use crate::paths::RunEnv;
use crate::state::{State, keys};
use crate::{Result, StoreError, io_error, settings};

/// Written into the staging dir; while it and the v1 dir both exist, the move is half done.
const MARKER: &str = ".migrated-from";

/// The points a crash can fall between (tests kill the process at each).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Step {
    /// The v1 locks are held and the staging dir exists.
    Locked,
    /// `raven.db` is written and checked in the staging dir.
    Database,
    /// `blobs/` is linked.
    Blobs,
    /// `settings.toml` and `state.json` are written.
    Settings,
    /// `dev/` is done.
    Dev,
    /// The staging dir is now `~/.raven`; the v1 dir is not renamed yet.
    Committed,
}

impl Step {
    pub const ALL: [Step; 6] =
        [Step::Locked, Step::Database, Step::Blobs, Step::Settings, Step::Dev, Step::Committed];

    pub const fn name(self) -> &'static str {
        match self {
            Step::Locked => "locked",
            Step::Database => "database",
            Step::Blobs => "blobs",
            Step::Settings => "settings",
            Step::Dev => "dev",
            Step::Committed => "committed",
        }
    }

    pub fn named(name: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|step| step.name() == name)
    }
}

/// The row counts of one database.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Counts {
    pub notes: i64,
    pub files: i64,
    pub sync_state: i64,
}

/// What a move did.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Report {
    pub from: PathBuf,
    pub to: PathBuf,
    /// Where the v1 dir is now.
    pub kept_as: PathBuf,
    /// The normal database's rows (none when the v1 dir had no `twozero.db`).
    pub counts: Option<Counts>,
    pub dev_counts: Option<Counts>,
    /// Blob files linked or copied.
    pub blobs: usize,
    /// Things worth saying that did not stop the move (a v1 key left behind, a bad settings file).
    pub notes: Vec<String>,
}

impl Report {
    /// The one line printed after the move.
    pub fn line(&self) -> String {
        let what = match self.counts {
            Some(counts) => format!("{} notes, {} files", counts.notes, counts.files),
            None => "no notes".to_owned(),
        };
        format!(
            "moved raven-tui's data from {} to {} ({what}); the old folder is kept as {}",
            self.from.display(),
            self.to.display(),
            self.kept_as.display()
        )
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Outcome {
    /// Nothing to move.
    NotNeeded,
    Migrated(Report),
    /// A move whose last rename was cut short was finished: the v1 dir is now at this path.
    Finished(PathBuf),
}

/// Moves the v1 data dir into `base` when it should (see the module docs). `hook` is called at
/// each [`Step`]; an error from it stops the move there, as a crash would.
///
/// A dev run (`IS_DEV=true`, `make tui`) never moves anything: the v1 folder holds the owner's
/// real notes, and a dev run touches only `~/.raven/dev/`. The next normal start does the move
/// (its v1 dev files included).
pub fn migrate_if_needed(
    env: &RunEnv,
    base: &Path,
    hook: &mut dyn FnMut(Step) -> std::io::Result<()>,
) -> Result<Outcome> {
    if env.is_dev {
        return Ok(Outcome::NotNeeded);
    }
    let Some(legacy) = env.legacy_dir() else { return Ok(Outcome::NotNeeded) };
    migrate(&legacy, base, hook)
}

/// [`migrate_if_needed`] with the v1 dir named.
pub fn migrate(
    legacy: &Path,
    base: &Path,
    hook: &mut dyn FnMut(Step) -> std::io::Result<()>,
) -> Result<Outcome> {
    if !legacy.is_dir() {
        return Ok(Outcome::NotNeeded);
    }
    if base.join("raven.db").exists() {
        // Done before, or never ours to do — unless the marker says the last rename was cut short.
        let marker = base.join(MARKER);
        let from = std::fs::read_to_string(&marker).ok();
        if from.as_deref().map(str::trim) == Some(&*legacy.to_string_lossy()) {
            let _locks = lock_legacy(legacy)?;
            // Another start may have finished it while this one waited for nothing.
            if !legacy.is_dir() || !marker.exists() {
                return Ok(Outcome::NotNeeded);
            }
            let kept_as = rename_legacy(legacy).map_err(unfinished)?;
            std::fs::remove_file(&marker).map_err(io_error(&marker)).map_err(unfinished)?;
            return Ok(Outcome::Finished(kept_as));
        }
        return Ok(Outcome::NotNeeded);
    }

    let _locks = lock_legacy(legacy)?;
    // Checked again with the locks held: a start that began at the same moment may have done
    // the whole move meanwhile (and renamed the v1 dir, so there was no lock left to take).
    if !legacy.is_dir() || base.join("raven.db").exists() {
        return Ok(Outcome::NotNeeded);
    }
    let staged = stage(legacy, base, hook).map_err(not_moved)?;
    let (staging, mut report) = staged;
    commit(&staging, base).map_err(not_moved)?;
    // From here ~/.raven holds the notes: a failure only leaves the v1 dir to rename, which the
    // next start does (the marker names it).
    hook(Step::Committed)
        .map_err(|error| unfinished(migration(format!("stopped at {}: {error}", Step::Committed.name()))))?;
    report.kept_as = rename_legacy(legacy).map_err(unfinished)?;
    let marker = base.join(MARKER);
    std::fs::remove_file(&marker).map_err(io_error(&marker)).map_err(unfinished)?;
    Ok(Outcome::Migrated(report))
}

/// Any failure before the commit: the v1 dir is as it was, and the next start tries again.
fn not_moved(error: StoreError) -> StoreError {
    match error {
        StoreError::Migration(_) | StoreError::LegacyInUse(_) => error,
        other => StoreError::Migration(other.to_string()),
    }
}

/// A failure after the commit: the notes are in ~/.raven, the v1 dir is not renamed yet.
fn unfinished(error: StoreError) -> StoreError {
    match error {
        StoreError::Migration(message) => StoreError::MigrationUnfinished(message),
        other => StoreError::MigrationUnfinished(other.to_string()),
    }
}

/// Steps 2–4: everything built in the staging dir, the marker last. Nothing outside it is written.
fn stage(
    legacy: &Path,
    base: &Path,
    hook: &mut dyn FnMut(Step) -> std::io::Result<()>,
) -> Result<(PathBuf, Report)> {
    let parent =
        base.parent().ok_or_else(|| migration(format!("{} has no parent folder", base.display())))?;
    let base_name = base.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
    crate::fsx::create_dir_owner_only(parent)?;
    discard_staging(parent, &base_name)?;
    let staging = parent.join(format!("{base_name}.migrating-{}", std::process::id()));
    crate::fsx::create_dir_owner_only(&staging)?;
    let step = |hook: &mut dyn FnMut(Step) -> std::io::Result<()>, step: Step| {
        hook(step).map_err(|error| migration(format!("stopped at {}: {error}", step.name())))
    };
    step(hook, Step::Locked)?;

    let mut report = Report { from: legacy.to_path_buf(), to: base.to_path_buf(), ..Report::default() };
    let normal = Names::NORMAL;
    report.counts = copy_database(&legacy.join(normal.db), &staging, &staging.join("raven.db"))?;
    step(hook, Step::Database)?;
    report.blobs += link_tree(&legacy.join(normal.blobs), &staging.join("blobs"))?;
    step(hook, Step::Blobs)?;
    carry_settings(legacy, &staging, normal, &mut report)?;
    step(hook, Step::Settings)?;

    let dev = Names::DEV;
    let has_dev = [dev.db, dev.blobs, dev.settings, dev.token].iter().any(|name| legacy.join(name).exists());
    if has_dev {
        let dev_dir = staging.join("dev");
        crate::fsx::create_dir_owner_only(&dev_dir)?;
        report.dev_counts = copy_database(&legacy.join(dev.db), &staging, &dev_dir.join("raven.db"))?;
        report.blobs += link_tree(&legacy.join(dev.blobs), &dev_dir.join("blobs"))?;
        carry_settings(legacy, &dev_dir, dev, &mut report)?;
    }
    step(hook, Step::Dev)?;

    let marker = staging.join(MARKER);
    crate::fsx::write_owner_only(&marker, legacy.to_string_lossy().as_bytes())?;
    Ok((staging, report))
}

fn migration(message: String) -> StoreError {
    StoreError::Migration(message)
}

/// The v1 file names of one run kind.
#[derive(Clone, Copy)]
struct Names {
    db: &'static str,
    blobs: &'static str,
    settings: &'static str,
    token: &'static str,
}

impl Names {
    const NORMAL: Self =
        Self { db: "twozero.db", blobs: "blobs", settings: "settings.json", token: "api-token" };
    const DEV: Self = Self {
        db: "twozero-dev.db",
        blobs: "blobs-dev",
        settings: "settings-dev.json",
        token: "api-token-dev",
    };
}

/// Holds the v1 app's single-instance locks, so it cannot start while its files move.
struct LegacyLocks {
    _files: Vec<std::fs::File>,
}

fn lock_legacy(legacy: &Path) -> Result<LegacyLocks> {
    let mut files = Vec::new();
    for name in ["lock", "lock-dev"] {
        let path = legacy.join(name);
        // No lock file: no v1 app has run there since locks came in, and none is running now.
        let Ok(file) = std::fs::OpenOptions::new().write(true).open(&path) else { continue };
        match file.try_lock() {
            Ok(()) => files.push(file),
            Err(std::fs::TryLockError::WouldBlock) => {
                return Err(StoreError::LegacyInUse(legacy.to_path_buf()));
            }
            Err(std::fs::TryLockError::Error(error)) => return Err(io_error(&path)(error)),
        }
    }
    Ok(LegacyLocks { _files: files })
}

/// Removes staging dirs a crashed move left behind (`<base>.migrating-<pid>`). Called with
/// the v1 locks held, so no other move is building one.
fn discard_staging(parent: &Path, base_name: &str) -> Result<()> {
    let prefix = format!("{base_name}.migrating-");
    let entries = std::fs::read_dir(parent).map_err(io_error(parent))?;
    for entry in entries.flatten() {
        if entry.file_name().to_string_lossy().starts_with(&prefix) {
            let path = entry.path();
            std::fs::remove_dir_all(&path).map_err(io_error(&path))?;
        }
    }
    Ok(())
}

/// The counts of `notes`, `files` and `sync_state`.
pub fn counts(conn: &Connection) -> Result<Counts> {
    let count = |table: &str| -> Result<i64> {
        Ok(conn.query_row(&format!("SELECT COUNT(*) FROM {table}"), [], |row| row.get(0))?)
    };
    Ok(Counts { notes: count("notes")?, files: count("files")?, sync_state: count("sync_state")? })
}

fn sync_rows(conn: &Connection) -> Result<Vec<(String, String)>> {
    let mut statement = conn.prepare("SELECT key, value FROM sync_state ORDER BY key")?;
    let rows = statement.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
    Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
}

fn sidecar(path: &Path, suffix: &str) -> PathBuf {
    PathBuf::from(format!("{}{suffix}", path.display()))
}

/// Copies the v1 database at `source` (and its `-wal`) into `target`, through a scratch copy
/// in `staging` so SQLite never opens the v1 file. `None` when there is no `source`.
fn copy_database(source: &Path, staging: &Path, target: &Path) -> Result<Option<Counts>> {
    if !source.exists() {
        return Ok(None);
    }
    let scratch_dir = staging.join(".scratch");
    crate::fsx::create_dir_owner_only(&scratch_dir)?;
    let scratch = scratch_dir.join("v1.db");
    // Raw copies of the file and its write-ahead log (no `-shm`: SQLite rebuilds the index from
    // the log). Nothing writes them meanwhile: the v1 lock is held.
    std::fs::copy(source, &scratch).map_err(io_error(source))?;
    let wal = sidecar(source, "-wal");
    if wal.exists() {
        std::fs::copy(&wal, sidecar(&scratch, "-wal")).map_err(io_error(&wal))?;
    }
    let (want, want_sync, want_version) = {
        let copy = Connection::open(&scratch)?;
        (counts(&copy)?, sync_rows(&copy)?, crate::schema::user_version(&copy)?)
    };
    {
        let copy = Connection::open(&scratch)?;
        let mut written = Connection::open(target)?;
        let backup = rusqlite::backup::Backup::new(&copy, &mut written)?;
        backup.run_to_completion(256, std::time::Duration::ZERO, None)?;
    }
    let written = Connection::open(target)?;
    let check: String = written.query_row("PRAGMA integrity_check", [], |row| row.get(0))?;
    if check != "ok" {
        return Err(migration(format!("the copied database failed its integrity check: {check}")));
    }
    let got = counts(&written)?;
    if got != want
        || sync_rows(&written)? != want_sync
        || crate::schema::user_version(&written)? != want_version
    {
        return Err(migration(format!(
            "the copied database does not match the old one ({got:?} vs {want:?})"
        )));
    }
    drop(written);
    std::fs::remove_dir_all(&scratch_dir).map_err(io_error(&scratch_dir))?;
    for suffix in ["", "-wal", "-shm"] {
        let path = sidecar(target, suffix);
        if path.exists() {
            crate::fsx::tighten(&path, false).map_err(io_error(&path))?;
        }
    }
    Ok(Some(want))
}

/// Hard-links every file under `from` into the same place under `to` (copies when a link
/// cannot be made, e.g. across volumes). The v1 files stay where they are. Returns how many.
fn link_tree(from: &Path, to: &Path) -> Result<usize> {
    if !from.is_dir() {
        return Ok(0);
    }
    crate::fsx::create_dir_owner_only(to)?;
    let mut done = 0;
    for entry in std::fs::read_dir(from).map_err(io_error(from))? {
        let entry = entry.map_err(io_error(from))?;
        let (source, target) = (entry.path(), to.join(entry.file_name()));
        if source.is_dir() {
            done += link_tree(&source, &target)?;
        } else if source.is_file() {
            if std::fs::hard_link(&source, &target).is_err() {
                std::fs::copy(&source, &target).map_err(io_error(&source))?;
            }
            done += 1;
        }
    }
    Ok(done)
}

/// The v1 state keys that do not come along (v2 plan §4 step 3: tabs, widths, sort and modes).
const DROPPED: &[&str] = &[
    keys::NOTES_WORKSPACE,
    keys::NOTES_FILES_WIDTH,
    keys::NOTES_SORT,
    keys::NOTES_MODES,
    "twozero.hnotes.sort",
];

/// The images choice v1 kept in `settings.json`; it becomes `[display] images`.
const IMAGES_KEY: &str = "twozero.tui.images";

/// Writes `settings.toml` and `state.json` into `dir` from the v1 `settings.json` and token.
fn carry_settings(legacy: &Path, dir: &Path, names: Names, report: &mut Report) -> Result<()> {
    let mut text = settings::TEMPLATE.to_owned();
    let mut set = |key: &str, value: &str, report: &mut Report| match settings::set_in_text(&text, key, value)
    {
        Ok(written) => text = written,
        Err(error) => report.notes.push(format!("{} was not carried over: {error}", key)),
    };
    let source = legacy.join(names.settings);
    match State::load(&source) {
        Ok(old) => {
            let mut state = State::in_memory().moved_to(&dir.join("state.json"));
            for (key, value) in old.values() {
                match key.as_str() {
                    keys::SERVER => {
                        if let Some(server) = value.as_str() {
                            set("server_url", server, report);
                        }
                    }
                    IMAGES_KEY => {
                        if let Some(mode) = value.as_str() {
                            set("display.images", if mode == "halfblocks" { "blocks" } else { mode }, report);
                        }
                    }
                    key if DROPPED.contains(&key) => {}
                    _ => {
                        state.set(key, value.clone());
                    }
                }
            }
            if let Some(Value::Object(graph)) = old.get(keys::GRAPH_SETTINGS) {
                for name in ["tags", "attachments", "orphans"] {
                    if let Some(on) = graph.get(name).and_then(Value::as_bool) {
                        set(&format!("graph.{name}"), &on.to_string(), report);
                    }
                }
            }
            if !state.values().is_empty() {
                state.save()?;
            }
        }
        Err(error) => report.notes.push(format!("{} was not carried over: {error}", names.settings)),
    }
    let token_path = legacy.join(names.token);
    if let Ok(token) = std::fs::read_to_string(&token_path)
        && !token.trim().is_empty()
    {
        set("api_token", token.trim(), report);
    }
    let anthropic =
        legacy.join(if names.db == Names::DEV.db { "anthropic-api-key-dev" } else { "anthropic-api-key" });
    if anthropic.exists() && !report.notes.iter().any(|note| note.starts_with("refine now uses OpenAI")) {
        report.notes.push(
            "refine now uses OpenAI: the anthropic key was left behind; add openai_api_key to settings.toml (:settings)"
                .to_owned(),
        );
    }
    crate::fsx::write_owner_only(&dir.join(settings::FILE_NAME), text.as_bytes())
}

/// Step 5's first rename. When `base` already exists (made by hand, or by a run that found no
/// v1 dir then), the staged entries move into it one by one — what is already there wins — with
/// `raven.db` last, since its presence is what says the move is done.
fn commit(staging: &Path, base: &Path) -> Result<()> {
    if !base.exists() {
        return std::fs::rename(staging, base).map_err(io_error(base));
    }
    merge(staging, base)?;
    std::fs::remove_dir_all(staging).map_err(io_error(staging))
}

fn merge(from: &Path, into: &Path) -> Result<()> {
    crate::fsx::create_dir_owner_only(into)?;
    let mut entries: Vec<_> =
        std::fs::read_dir(from).map_err(io_error(from))?.filter_map(std::result::Result::ok).collect();
    // The database last: until it is there, the next start does the move again.
    entries.sort_by_key(|entry| entry.file_name().to_string_lossy().starts_with("raven.db"));
    for entry in entries {
        let (source, target) = (entry.path(), into.join(entry.file_name()));
        if source.is_dir() && target.is_dir() {
            merge(&source, &target)?;
        } else if !target.exists() {
            std::fs::rename(&source, &target).map_err(io_error(&target))?;
        }
    }
    Ok(())
}

/// Step 5's second rename: the v1 dir becomes `<name>.migrated-<date>` beside itself.
fn rename_legacy(legacy: &Path) -> Result<PathBuf> {
    let name = legacy.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
    let stem = format!("{name}.migrated-{}", today());
    let mut kept_as = legacy.with_file_name(&stem);
    let mut n = 2;
    while kept_as.exists() {
        kept_as = legacy.with_file_name(format!("{stem}-{n}"));
        n += 1;
    }
    std::fs::rename(legacy, &kept_as).map_err(io_error(legacy))?;
    Ok(kept_as)
}

/// The date today (UTC) as `YYYY-MM-DD`.
fn today() -> String {
    let seconds = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_secs());
    let (year, month, day) = civil_from_days(i64::try_from(seconds / 86_400).unwrap_or(0));
    format!("{year:04}-{month:02}-{day:02}")
}

/// Howard Hinnant's `civil_from_days`.
fn civil_from_days(days: i64) -> (i64, u32, u32) {
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = u32::try_from(doy - (153 * mp + 2) / 5 + 1).unwrap_or(1);
    let month = u32::try_from(if mp < 10 { mp + 3 } else { mp - 9 }).unwrap_or(1);
    (yoe + era * 400 + i64::from(month <= 2), month, day)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn dates_are_civil() {
        assert_eq!(civil_from_days(0), (1970, 1, 1));
        assert_eq!(civil_from_days(20_407), (2025, 11, 15));
        assert_eq!(civil_from_days(11_016), (2000, 2, 29));
    }

    #[test]
    fn step_names_round_trip() {
        for step in Step::ALL {
            assert_eq!(Step::named(step.name()), Some(step));
        }
    }
}
