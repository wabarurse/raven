//! The sync engine — ports of `shared/notesEngine/src/sync/push.ts`, `pull.ts` and the
//! `syncNow` of `scheduler.ts`, statement for statement: a second client must not damage what
//! the server holds, so the SQL, the order of the steps and the conditions are the
//! TypeScript's, and the cases of `sync.test.ts` run against this file (`tests/sync.rs`).
//!
//! The engine owns no thread and no connection. It is handed a [`Store`] (the sync worker's
//! own connection to the database file) and an [`Observer`] for the status; one caller runs
//! one call at a time, which is the TypeScript's single flight.

use raven_core::titles::{TitleKind, next_title_sql};
use raven_store::blobs::{original_rel, thumbnail_rel};
use raven_store::sync_state::REVISION_CURSOR;
use raven_store::{BlobDir, Store, StoreError};
use reqwest::Method;
use rusqlite::types::Value as Sql;
use rusqlite::{OptionalExtension as _, params, params_from_iter};

use crate::api::{ApiClient, ApiError, encode_uri_component};
use crate::status::{ErrorKind, Observer, Progress, Status};
use crate::wire::{PullResponse, PushRequest, PushResponse, SyncFilePushWire, SyncNoteWire};

#[derive(Debug, thiserror::Error)]
pub enum SyncError {
    #[error(transparent)]
    Api(#[from] ApiError),
    #[error(transparent)]
    Store(#[from] StoreError),
    /// A file is queued for upload but its bytes are gone from the blob dir.
    #[error("an attachment is missing from local storage. its upload is still pending.")]
    MissingAttachment,
}

impl From<rusqlite::Error> for SyncError {
    fn from(error: rusqlite::Error) -> Self {
        Self::Store(error.into())
    }
}

impl SyncError {
    /// `isApiTokenRejected(err) ? 'token' : 'other'`.
    pub fn kind(&self) -> ErrorKind {
        match self {
            Self::Api(error) if error.is_token_rejected() => ErrorKind::Token,
            _ => ErrorKind::Other,
        }
    }
}

type Result<T> = std::result::Result<T, SyncError>;

/// One statement of a batch.
struct Op {
    sql: String,
    params: Vec<Sql>,
}

impl Op {
    fn new(sql: impl Into<String>, params: Vec<Sql>) -> Self {
        Self { sql: sql.into(), params }
    }
}

fn text(value: &str) -> Sql {
    Sql::Text(value.to_owned())
}

fn flag(value: bool) -> Sql {
    Sql::Integer(i64::from(value))
}

/// `sql.batch(ops)`: all of them or none.
fn batch(store: &Store, ops: &[Op]) -> Result<()> {
    let tx = store.connection().unchecked_transaction()?;
    for op in ops {
        tx.execute(&op.sql, params_from_iter(op.params.iter()))?;
    }
    tx.commit()?;
    Ok(())
}

struct DirtyNote {
    id: String,
    title: String,
    content: String,
    is_pinned: bool,
    is_public: bool,
    is_deleted: bool,
    created_at: String,
    updated_at: String,
    base_updated_at: Option<String>,
}

struct DirtyFile {
    id: String,
    name: String,
    ext: String,
    mime_type: String,
    size_bytes: i64,
    is_pinned: bool,
    is_deleted: bool,
    created_at: String,
    updated_at: String,
    blob_dirty: bool,
}

/// Rows that still wait for a push (`countPending`).
pub fn count_pending(store: &Store) -> Result<usize> {
    let n: i64 = store.connection().query_row(
        "SELECT (SELECT COUNT(*) FROM notes WHERE dirty = 1)
              + (SELECT COUNT(*) FROM files WHERE dirty = 1 OR blob_dirty = 1) AS n",
        [],
        |row| row.get(0),
    )?;
    Ok(usize::try_from(n).unwrap_or(0))
}

fn local_dirty(store: &Store, table: &str, id: &str) -> Result<bool> {
    let dirty: Option<i64> = store
        .connection()
        .query_row(&format!("SELECT dirty FROM {table} WHERE id = ?1"), [id], |row| row.get(0))
        .optional()?;
    Ok(dirty == Some(1))
}

/// The proxy content URL has no extension; recover it from a MinIO-style URL if present, else
/// `bin` (it only names the local cache file). `/original\.([a-z0-9]+)/i`.
pub fn ext_from_url(url: &str) -> String {
    let lower = url.to_ascii_lowercase();
    let mut from = 0;
    while let Some(found) = lower[from..].find("original.") {
        let start = from + found + "original.".len();
        let ext: String = lower[start..].chars().take_while(char::is_ascii_alphanumeric).collect();
        if !ext.is_empty() {
            return ext;
        }
        from = start;
    }
    "bin".to_owned()
}

fn wall_millis() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_millis() as u64)
}

/// The engine: where the server is and where the blobs are.
#[derive(Clone, Debug)]
pub struct Engine {
    api: ApiClient,
    blobs: BlobDir,
}

impl Engine {
    pub fn new(api: ApiClient, blobs: BlobDir) -> Self {
        Self { api, blobs }
    }

    pub fn api(&self) -> &ApiClient {
        &self.api
    }

    /// `syncNow`: push, then pull, then the status says what is left. A failure is reported
    /// through the status (and returned, for whoever wants the words); local changes stay
    /// queued for the next run.
    pub async fn sync_now(&self, store: &mut Store, observer: &mut dyn Observer) -> Result<()> {
        let run = async {
            // Publish local edits before applying the remote delta. A final pull also
            // reconciles writes the server rejected because another device was newer.
            self.push(store, observer).await?;
            self.pull(store, observer).await?;
            observer.mark_synced(wall_millis());
            let pending = count_pending(store)?;
            observer.set_status(if pending > 0 { Status::Pending } else { Status::Idle }, None);
            Ok(())
        };
        let result: Result<()> = run.await;
        if let Err(error) = &result {
            observer.set_status(Status::Error, Some(error.kind()));
        }
        result
    }

    /// Not in the TypeScript: the cursor and the queued deletions are tied to the server they
    /// were made against (`Store::bind_sync_server`), so a device pointed at another server
    /// pulls all of it and deletes nothing there. Runs before every push and every pull.
    fn bind(&self, store: &mut Store) -> Result<()> {
        store.bind_sync_server(&self.api.base())?;
        Ok(())
    }

    /// Uploads what this device changed. `Ok(false)` when there was nothing to send.
    pub async fn push(&self, store: &mut Store, observer: &mut dyn Observer) -> Result<bool> {
        self.bind(store)?;
        let notes = dirty_notes(store)?;
        let files = dirty_files(store)?;
        if notes.is_empty() && files.is_empty() {
            return Ok(false);
        }
        observer.set_status(Status::Pushing, None);
        let result = self.do_push(store, observer, &notes, &files).await;
        if let Err(error) = &result {
            observer.set_status(Status::Error, Some(error.kind()));
        }
        result
    }

    async fn do_push(
        &self,
        store: &mut Store,
        observer: &mut dyn Observer,
        notes: &[DirtyNote],
        files: &[DirtyFile],
    ) -> Result<bool> {
        let base = self.api.base();

        // 1. Dirty file bytes first (blobs-first: an interrupted push leaves only orphaned
        //    objects at deterministic keys, overwritten on retry).
        for file in files {
            if file.blob_dirty && !file.is_deleted {
                let rel = original_rel(&file.id, &file.ext);
                let Some(bytes) = self.blobs.read(&rel) else { return Err(SyncError::MissingAttachment) };
                let url = format!(
                    "{base}/api/sync/files/{}/blob?ext={}&mime={}",
                    file.id,
                    encode_uri_component(&file.ext),
                    encode_uri_component(&file.mime_type)
                );
                self.api.upload(&url, bytes, &file.mime_type).await?;
            }
        }

        // 2. Metadata manifest (LWW resolved server-side on updated_at).
        let request = PushRequest {
            client_time: store.now_iso(),
            notes: notes
                .iter()
                .map(|n| SyncNoteWire {
                    base_updated_at: n.base_updated_at.clone(),
                    id: n.id.clone(),
                    title: Some(n.title.clone()),
                    content: n.content.clone(),
                    is_pinned: n.is_pinned,
                    is_public: n.is_public,
                    is_deleted: n.is_deleted,
                    created_at: n.created_at.clone(),
                    updated_at: n.updated_at.clone(),
                })
                .collect(),
            files: files
                .iter()
                .map(|f| SyncFilePushWire {
                    id: f.id.clone(),
                    name: f.name.clone(),
                    ext: f.ext.clone(),
                    mime_type: f.mime_type.clone(),
                    size_bytes: f.size_bytes,
                    // Deterministic: the server renders a thumbnail for PDFs on blob upload.
                    has_thumbnail: f.mime_type == "application/pdf",
                    is_pinned: f.is_pinned,
                    is_deleted: f.is_deleted,
                    created_at: f.created_at.clone(),
                    updated_at: f.updated_at.clone(),
                })
                .collect(),
        };
        let body = serde_json::to_string(&request).expect("a push request is plain data");
        let response: PushResponse = self.api.fetch(Method::POST, "/api/sync/push", Some(body)).await?;

        // 3. Clear flags — but only on rows unchanged since the snapshot, so an edit made
        //    mid-push keeps its dirty flag and rides the next push.
        let mut ops = Vec::new();
        for n in notes {
            let remote = response.notes.as_ref().and_then(|rows| rows.iter().find(|row| row.id == n.id));
            let Some(remote) = remote else {
                ops.push(Op::new(
                    "UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?",
                    vec![text(&n.id), text(&n.updated_at)],
                ));
                continue;
            };
            let remote_title = remote.title.as_deref().filter(|title| !title.is_empty());
            // Keep the losing local text as a normal, syncable note. Never silently discard
            // simultaneous/offline edits, including edits versus deletion.
            let displaced = !n.is_deleted
                && (remote.content != n.content
                    || remote_title.is_some_and(|title| title != n.title)
                    || remote.is_deleted);
            if displaced {
                let ts = store.now_iso();
                // is_public stays 0: a conflict copy is a new note and must not inherit the
                // original's public web page.
                ops.push(Op::new(
                    "INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, dirty)
                     SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?",
                    vec![
                        text(&uuid::Uuid::new_v4().to_string()),
                        text(&format!("{} (conflict copy {})", n.title, ts.replace([':', '.'], "-"))),
                        text(&ts),
                        text(&ts),
                        text(&n.id),
                        text(&n.updated_at),
                    ],
                ));
            }
            ops.push(Op::new(
                "UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?",
                vec![
                    text(remote_title.unwrap_or(&n.title)),
                    text(&remote.content),
                    flag(remote.is_pinned),
                    flag(remote.is_public),
                    flag(remote.is_deleted),
                    text(&remote.updated_at),
                    text(&remote.updated_at),
                    text(&n.id),
                    text(&n.updated_at),
                ],
            ));
            // The server now holds exactly what this device sent, so a keystroke made
            // mid-flight builds on that revision — record it (the row stays dirty) or the next
            // push would present the device's own text as a foreign concurrent edit and the
            // server would keep it as a "(conflict copy …)". A displaced row keeps its old
            // base: the competing text must still be preserved when the local edit is retried
            // (WAB-226).
            if !displaced {
                ops.push(Op::new(
                    "UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?",
                    vec![text(&remote.updated_at), text(&n.id), text(&n.updated_at)],
                ));
            }
        }
        for f in files {
            ops.push(Op::new(
                "UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?",
                vec![flag(f.mime_type == "application/pdf"), text(&f.id), text(&f.updated_at)],
            ));
        }
        if !ops.is_empty() {
            batch(store, &ops)?;
        }
        // Files (and legacy servers without canonical rows) need a replay when the server
        // rejected a stale write that predates our current pull cursor.
        if let Some(applied) = response.applied
            && (applied.files < files.len() || (response.notes.is_none() && applied.notes < notes.len()))
        {
            store.set_sync_state(REVISION_CURSOR, "0")?;
        }
        observer.remote_changed();
        Ok(true)
    }

    /// Applies what other devices changed. `Ok(true)` when anything shown may have changed.
    pub async fn pull(&self, store: &mut Store, observer: &mut dyn Observer) -> Result<bool> {
        self.pull_with(store, observer, &mut |_| {}).await
    }

    /// [`pull`](Self::pull), with a call between its reads and its batch — where another
    /// connection's write can land in the real app. Tests put one there.
    pub async fn pull_with(
        &self,
        store: &mut Store,
        observer: &mut dyn Observer,
        before_batch: &mut dyn FnMut(&Store),
    ) -> Result<bool> {
        self.bind(store)?;
        let cursor = store.sync_state(REVISION_CURSOR)?.unwrap_or_else(|| "0".to_owned());
        observer.set_status(Status::Pulling, None);
        let result = self.do_pull(store, observer, &cursor, before_batch).await;
        if let Err(error) = &result {
            observer.set_status(Status::Error, Some(error.kind()));
        }
        result
    }

    async fn do_pull(
        &self,
        store: &mut Store,
        observer: &mut dyn Observer,
        cursor: &str,
        before_batch: &mut dyn FnMut(&Store),
    ) -> Result<bool> {
        let base = self.api.base();
        let path = format!("/api/sync/pull?cursor={}", encode_uri_component(cursor));
        let resp: PullResponse = self.api.fetch(Method::GET, &path, None).await?;

        // Publish how big this delta is so the UI can show "syncing… 24/126" instead of an
        // unqualified spinner over an empty list.
        let meta_total = resp.notes.len() + resp.files.len();
        observer.set_progress(Some(Progress { done: 0, total: meta_total }));

        let mut ops = Vec::new();
        let mut changed = false;

        // --- Notes: local dirty rows win (their edits are still un-pushed). ---
        for n in &resp.notes {
            if local_dirty(store, "notes", &n.id)? {
                continue;
            }
            changed = true;
            let title = n.title.as_deref().map(str::trim).filter(|title| !title.is_empty());
            ops.push(Op::new(
                format!(
                    "INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at, dirty)
                     VALUES (?, COALESCE(?, (SELECT title FROM notes WHERE id = ?), {next}), ?, ?, ?, ?, ?, ?, ?, 0)
                     ON CONFLICT(id) DO UPDATE SET
                       title = excluded.title, content = excluded.content, is_pinned = excluded.is_pinned,
                       is_public = excluded.is_public,
                       is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0
                     WHERE notes.dirty = 0",
                    next = next_title_sql(TitleKind::Note)
                ),
                vec![
                    text(&n.id),
                    title.map_or(Sql::Null, text),
                    text(&n.id),
                    text(&n.content),
                    flag(n.is_pinned),
                    flag(n.is_public),
                    flag(n.is_deleted),
                    text(&n.created_at),
                    text(&n.updated_at),
                    text(&n.updated_at),
                ],
            ));
        }

        // --- Files: metadata rows now; blobs downloaded after the batch. ---
        struct Fetch {
            id: String,
            ext: String,
            url: String,
            thumbnail_url: Option<String>,
        }
        let mut to_fetch: Vec<Fetch> = Vec::new();
        let mut to_drop: Vec<(String, String)> = Vec::new();
        for f in &resp.files {
            if local_dirty(store, "files", &f.id)? {
                continue;
            }
            changed = true;
            // The proxy URL never carries the extension, so `bin` here means "unknown": keep the
            // row's own ext (and with it the cached `original.<ext>`) — the drop and the blob
            // fetch below must use the same name.
            let mut ext = ext_from_url(&f.url);
            if ext == "bin"
                && let Some(local) = store
                    .connection()
                    .query_row("SELECT ext FROM files WHERE id = ?1", [&f.id], |row| row.get::<_, String>(0))
                    .optional()?
            {
                ext = local;
            }
            let thumbnail_url = f.thumbnail_url.clone().filter(|url| !url.is_empty());
            ops.push(Op::new(
                "INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
                 VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 0, 0)
                 ON CONFLICT(id) DO UPDATE SET
                   name = excluded.name,
                   ext = CASE WHEN excluded.ext = 'bin' THEN files.ext ELSE excluded.ext END,
                   mime_type = excluded.mime_type,
                   size_bytes = excluded.size_bytes, has_thumbnail = excluded.has_thumbnail,
                   is_pinned = excluded.is_pinned, is_deleted = excluded.is_deleted,
                   updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0
                 WHERE files.dirty = 0 AND files.blob_dirty = 0",
                vec![
                    text(&f.id),
                    text(&f.name),
                    text(&ext),
                    text(&f.mime_type),
                    Sql::Integer(f.size_bytes),
                    flag(thumbnail_url.is_some()),
                    flag(f.is_pinned),
                    flag(f.is_deleted),
                    text(&f.created_at),
                    text(&f.updated_at),
                ],
            ));
            if f.is_deleted {
                to_drop.push((f.id.clone(), ext));
            } else {
                to_fetch.push(Fetch { id: f.id.clone(), ext, url: f.url.clone(), thumbnail_url });
            }
        }

        before_batch(store);
        if !ops.is_empty() {
            batch(store, &ops)?;
        }
        observer.set_progress(Some(Progress { done: meta_total, total: meta_total }));

        // Best-effort blob cache maintenance (failures just leave storage_cached=0, so the UI
        // falls back to the stable proxy URL — still works online). Retry uncached attachments
        // even when there is no new server delta. A failed download must not be stranded
        // behind an advanced metadata cursor.
        for (id, ext, has_thumbnail) in uncached_files(store)? {
            if !to_fetch.iter().any(|fetch| fetch.id == id) {
                let thumbnail_url = has_thumbnail.then(|| format!("{base}/api/files/{id}/thumbnail"));
                to_fetch.push(Fetch {
                    url: format!("{base}/api/files/{id}/content"),
                    id,
                    ext,
                    thumbnail_url,
                });
            }
        }
        // Blob downloads dominate a cold start; count each one.
        let mut done = meta_total;
        let total = meta_total + to_fetch.len();
        observer.set_progress(Some(Progress { done, total }));
        for (id, ext) in &to_drop {
            if local_dirty(store, "files", id)? {
                continue;
            }
            let _ = self.blobs.remove(&original_rel(id, ext));
            let _ = self.blobs.remove(&thumbnail_rel(id));
        }
        const CACHED: &str = "UPDATE files SET storage_cached = 1 WHERE id = ?1 AND dirty = 0";
        for fetch in &to_fetch {
            observer.set_progress(Some(Progress { done, total }));
            done += 1;
            if local_dirty(store, "files", &fetch.id)? {
                continue;
            }
            let original = original_rel(&fetch.id, &fetch.ext);
            if self.blobs.has(&original) {
                store.connection().execute(CACHED, params![fetch.id])?;
                continue;
            }
            // A failure leaves the file uncached; the next pull tries again.
            let Ok(bytes) = self.api.download(&fetch.url).await else { continue };
            if self.blobs.write(&original, &bytes).is_err() {
                continue;
            }
            changed = true;
            if let Some(url) = &fetch.thumbnail_url {
                let thumbnail = match self.api.download(url).await {
                    Ok(bytes) => self.blobs.write(&thumbnail_rel(&fetch.id), &bytes).is_ok(),
                    Err(_) => false,
                };
                if !thumbnail {
                    continue;
                }
            }
            store.connection().execute(CACHED, params![fetch.id])?;
        }

        // A local edit may have arrived while the request or SQLite batch was in flight.
        // Replay this delta after uploading it instead of losing its remote counterpart.
        // Older servers omit cursor: request full hydration on retry.
        if count_pending(store)? == 0
            && let Some(cursor) = resp.cursor.as_deref().filter(|cursor| !cursor.is_empty())
        {
            store.set_sync_state(REVISION_CURSOR, cursor)?;
        }
        observer.set_progress(Some(Progress { done: total, total }));
        if changed {
            observer.remote_changed();
        }
        Ok(changed)
    }
}

/// `(id, ext, has_thumbnail)` of the files whose bytes are not on this device yet.
fn uncached_files(store: &Store) -> Result<Vec<(String, String, bool)>> {
    let mut statement = store.connection().prepare(
        "SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0",
    )?;
    let rows = statement
        .query_map([], |row| Ok((row.get(0)?, row.get(1)?, row.get::<_, i64>(2)? != 0)))?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

fn dirty_notes(store: &Store) -> Result<Vec<DirtyNote>> {
    let mut statement = store.connection().prepare(
        "SELECT id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at FROM notes WHERE dirty = 1",
    )?;
    let rows = statement
        .query_map([], |row| {
            Ok(DirtyNote {
                id: row.get(0)?,
                title: row.get(1)?,
                content: row.get(2)?,
                is_pinned: row.get::<_, i64>(3)? == 1,
                is_public: row.get::<_, i64>(4)? == 1,
                is_deleted: row.get::<_, i64>(5)? == 1,
                created_at: row.get(6)?,
                updated_at: row.get(7)?,
                base_updated_at: row.get(8)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

fn dirty_files(store: &Store) -> Result<Vec<DirtyFile>> {
    let mut statement = store.connection().prepare(
        "SELECT id, name, ext, mime_type, size_bytes, is_pinned, is_deleted, created_at, updated_at, blob_dirty FROM files WHERE dirty = 1 OR blob_dirty = 1",
    )?;
    let rows = statement
        .query_map([], |row| {
            Ok(DirtyFile {
                id: row.get(0)?,
                name: row.get(1)?,
                ext: row.get(2)?,
                mime_type: row.get(3)?,
                size_bytes: row.get(4)?,
                is_pinned: row.get::<_, i64>(5)? == 1,
                is_deleted: row.get::<_, i64>(6)? == 1,
                created_at: row.get(7)?,
                updated_at: row.get(8)?,
                blob_dirty: row.get::<_, i64>(9)? == 1,
            })
        })?
        .collect::<rusqlite::Result<_>>()?;
    Ok(rows)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_cache_extension_comes_from_an_object_store_url_or_is_bin() {
        assert_eq!(ext_from_url("http://h:9000/twozero2/files/a/original.PNG?X-Amz=1"), "png");
        assert_eq!(ext_from_url("http://h/api/files/a/content"), "bin");
        assert_eq!(ext_from_url("http://h/original./files/b/original.pdf"), "pdf");
        assert_eq!(ext_from_url(""), "bin");
    }

    /// The statements are the TypeScript's: a change there must be looked at here.
    #[test]
    fn the_statements_are_the_typescript_ones() {
        let squash = |text: &str| text.split_whitespace().collect::<Vec<_>>().join(" ");
        let rust = squash(include_str!("sync.rs"));
        let push = squash(include_str!("../../../../../shared/notesEngine/src/sync/push.ts"));
        let pull = squash(include_str!("../../../../../shared/notesEngine/src/sync/pull.ts"));
        for statement in [
            "UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?",
            "SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?",
            "UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?",
            "UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?",
            "UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?",
        ] {
            assert!(push.contains(statement), "push.ts no longer has: {statement}");
            assert!(rust.contains(statement), "sync.rs no longer has: {statement}");
        }
        for statement in [
            "is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0 WHERE notes.dirty = 0",
            "updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0 WHERE files.dirty = 0 AND files.blob_dirty = 0",
            "SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0",
        ] {
            assert!(pull.contains(statement), "pull.ts no longer has: {statement}");
            assert!(rust.contains(statement), "sync.rs no longer has: {statement}");
        }
    }
}
