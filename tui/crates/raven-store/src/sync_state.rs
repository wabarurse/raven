//! The `sync_state` key/value table: the pull cursor lives here (`getSyncState` /
//! `setSyncState` in `local/adapter.ts`).

use rusqlite::OptionalExtension as _;

use crate::{Result, Store};

/// The key of the pull cursor: the server's revision this device has caught up with.
pub const REVISION_CURSOR: &str = "revision_cursor";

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
}
