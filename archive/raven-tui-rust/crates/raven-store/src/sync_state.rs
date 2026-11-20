//! The `sync_state` key/value table: the pull cursor lives here (`getSyncState` /
//! `setSyncState` in `local/adapter.ts`), next to the server it was counted on.

use rusqlite::OptionalExtension as _;

use crate::{Result, Store};

/// The key of the pull cursor: the server's revision this device has caught up with.
pub const REVISION_CURSOR: &str = "revision_cursor";

/// The key of the server this database last synced with. The cursor is that server's revision
/// and means nothing to another one. The TypeScript has no such key (the desktop keeps the old
/// cursor when its server setting changes).
pub const SYNC_SERVER: &str = "sync_server";

impl Store {
    pub fn sync_state(&self, key: &str) -> Result<Option<String>> {
        Ok(self
            .connection()
            .query_row("SELECT value FROM sync_state WHERE key = ?1", [key], |row| row.get(0))
            .optional()?)
    }

    pub fn set_sync_state(&self, key: &str, value: &str) -> Result<()> {
        self.connection().execute(
            "INSERT INTO sync_state (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            [key, value],
        )?;
        Ok(())
    }

    /// Ties the sync state to `server`, before anything is sent to it. `Ok(true)` when the
    /// database was synced with another server (or with one nobody recorded) and has been made
    /// ready for this one:
    ///
    /// - the cursor goes back to 0, so the next pull brings everything this server holds;
    /// - a deletion that was still waiting to be uploaded is taken off the queue. It was made
    ///   while another server was in use and must not delete a note on this one. The note stays
    ///   in the trash here unless this server holds it, in which case the pull brings it back.
    ///
    /// Nothing else changes: notes already synced stay on this device and are not uploaded
    /// (they are not dirty), and notes written or edited here that never reached a server stay
    /// queued. They go to this server under the usual rule, which keeps any text they displace
    /// as a conflict copy.
    pub fn bind_sync_server(&mut self, server: &str) -> Result<bool> {
        let bound = self.sync_state(SYNC_SERVER)?;
        if bound.as_deref() == Some(server) {
            return Ok(false);
        }
        // A database from before this key existed has a cursor and no server: it is treated as
        // one that moved. A database that never synced has neither, and nothing to undo.
        let moved = bound.is_some() || self.sync_state(REVISION_CURSOR)?.is_some_and(|cursor| cursor != "0");
        let tx = self.connection().unchecked_transaction()?;
        const SET: &str = "INSERT INTO sync_state (key, value) VALUES (?1, ?2) ON CONFLICT(key) DO UPDATE SET value = excluded.value";
        if moved {
            tx.execute(SET, [REVISION_CURSOR, "0"])?;
            tx.execute("UPDATE notes SET dirty = 0 WHERE dirty = 1 AND is_deleted = 1", [])?;
            tx.execute(
                "UPDATE files SET dirty = 0, blob_dirty = 0 WHERE (dirty = 1 OR blob_dirty = 1) AND is_deleted = 1",
                [],
            )?;
        }
        tx.execute(SET, [SYNC_SERVER, server])?;
        tx.commit()?;
        Ok(moved)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_value_is_absent_then_set_then_replaced() {
        let store = Store::open_in_memory().expect("opens");
        assert_eq!(store.sync_state(REVISION_CURSOR).expect("reads"), None);
        store.set_sync_state(REVISION_CURSOR, "7").expect("sets");
        store.set_sync_state(REVISION_CURSOR, "9").expect("replaces");
        assert_eq!(store.sync_state(REVISION_CURSOR).expect("reads").as_deref(), Some("9"));
    }

    fn dirty(store: &Store, id: &str) -> i64 {
        store
            .connection()
            .query_row("SELECT dirty FROM notes WHERE id = ?1", [id], |row| row.get(0))
            .expect("reads")
    }

    #[test]
    fn the_cursor_and_the_queued_deletions_belong_to_one_server() {
        use crate::NoteWrite;
        const A: &str = "http://127.0.0.1:1";
        const B: &str = "http://127.0.0.1:2";
        let mut store = Store::open_in_memory().expect("opens");
        let cursor = |store: &Store| store.sync_state(REVISION_CURSOR).expect("reads");

        // A database that never synced: the server is recorded, the queue is left alone.
        let trashed =
            store.create_note(&NoteWrite::content("trashed before the first sync")).expect("creates");
        store.delete_note(&trashed.id).expect("deletes");
        assert!(!store.bind_sync_server(A).expect("binds"));
        assert_eq!((cursor(&store), dirty(&store, &trashed.id)), (None, 1));

        // The same server again changes nothing.
        store.set_sync_state(REVISION_CURSOR, "41").expect("sets");
        assert!(!store.bind_sync_server(A).expect("binds"));
        assert_eq!(cursor(&store).as_deref(), Some("41"));

        // Another server: the cursor starts over, a queued deletion is not carried across,
        // and a queued edit is.
        let edited = store.create_note(&NoteWrite::content("written here")).expect("creates");
        assert!(store.bind_sync_server(B).expect("binds"));
        assert_eq!(cursor(&store).as_deref(), Some("0"));
        assert_eq!(store.sync_state(SYNC_SERVER).expect("reads").as_deref(), Some(B));
        assert_eq!((dirty(&store, &trashed.id), dirty(&store, &edited.id)), (0, 1));
        assert_eq!(store.get_note(&edited.id).expect("reads").expect("kept").content, "written here");
        assert!(!store.bind_sync_server(B).expect("binds"));
    }

    /// A database written before the server was recorded: nobody knows whose cursor it holds.
    #[test]
    fn a_cursor_without_a_recorded_server_is_not_trusted() {
        let mut store = Store::open_in_memory().expect("opens");
        store.set_sync_state(REVISION_CURSOR, "41").expect("sets");
        assert!(store.bind_sync_server("http://127.0.0.1:1").expect("binds"));
        assert_eq!(store.sync_state(REVISION_CURSOR).expect("reads").as_deref(), Some("0"));
    }
}
