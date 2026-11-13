//! The file rows as the UI reads them: ports of `listFiles`, `getFile` and `renameFile` in
//! `shared/notesEngine/src/local/repo.ts`. Creating and deleting live next to the blob cache
//! (`blobs.rs`).

use rusqlite::{OptionalExtension, Row, params};

use crate::blobs::{original_rel, thumbnail_rel};
use crate::{Result, Store};

/// An attachment (`FileAsset` in `types.ts`), with where its bytes are in the blob cache.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileAsset {
    pub id: String,
    pub name: String,
    pub ext: String,
    pub mime_type: String,
    pub size_bytes: u64,
    pub has_thumbnail: bool,
    pub is_bookmarked: bool,
    /// The original is in the blob cache of this device.
    pub cached: bool,
    pub created_at: String,
    pub updated_at: String,
}

impl FileAsset {
    /// The original's place in the blob cache.
    pub fn original_rel(&self) -> String {
        original_rel(&self.id, &self.ext)
    }

    pub fn thumbnail_rel(&self) -> String {
        thumbnail_rel(&self.id)
    }
}

const FILE_COLUMNS: &str =
    "id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, storage_cached, created_at, updated_at";

fn to_file(row: &Row) -> rusqlite::Result<FileAsset> {
    Ok(FileAsset {
        id: row.get(0)?,
        name: row.get(1)?,
        ext: row.get(2)?,
        mime_type: row.get(3)?,
        size_bytes: row.get::<_, i64>(4)?.max(0) as u64,
        has_thumbnail: row.get::<_, i64>(5)? != 0,
        is_bookmarked: row.get::<_, i64>(6)? != 0,
        cached: row.get::<_, i64>(7)? != 0,
        created_at: row.get(8)?,
        updated_at: row.get(9)?,
    })
}

impl Store {
    /// Every file that is not in the trash, pinned first, then newest first.
    pub fn list_files(&self) -> Result<Vec<FileAsset>> {
        let mut statement = self.connection().prepare_cached(&format!(
            "SELECT {FILE_COLUMNS} FROM files WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC"
        ))?;
        let files = statement.query_map([], to_file)?.collect::<rusqlite::Result<Vec<_>>>()?;
        Ok(files)
    }

    pub fn get_file(&self, id: &str) -> Result<Option<FileAsset>> {
        let mut statement = self
            .connection()
            .prepare_cached(&format!("SELECT {FILE_COLUMNS} FROM files WHERE id = ?1 AND is_deleted = 0"))?;
        Ok(statement.query_row([id], to_file).optional()?)
    }

    /// Gives a file another name and queues the row for upload. The caller has checked the name
    /// (`raven_core::attachments::valid_file_name`). `None` when the file is gone.
    pub fn rename_file(&mut self, id: &str, name: &str) -> Result<Option<FileAsset>> {
        let ts = self.now_iso();
        self.connection().execute(
            "UPDATE files SET name = ?1, updated_at = ?2, dirty = 1 WHERE id = ?3 AND is_deleted = 0",
            params![name, ts, id],
        )?;
        self.get_file(id)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::BlobDir;

    fn store() -> (tempfile::TempDir, BlobDir, Store) {
        let dir = tempfile::tempdir().expect("temp dir");
        let blobs = BlobDir::new(dir.path().join("blobs"));
        (dir, blobs, Store::open_in_memory().expect("store"))
    }

    #[test]
    fn files_list_newest_first_without_the_trash() {
        let (_dir, blobs, mut store) = store();
        let first = store.create_file_from_bytes(&blobs, "a.png", "image/png", b"one").expect("a");
        let second = store.create_file_from_bytes(&blobs, "b.pdf", "application/pdf", b"twotwo").expect("b");
        let third = store.create_file_from_bytes(&blobs, "c.mp4", "video/mp4", b"3").expect("c");
        store.delete_file(&third).expect("delete");

        let files = store.list_files().expect("list");
        assert_eq!(files.iter().map(|file| file.id.as_str()).collect::<Vec<_>>(), [&second, &first]);
        let pdf = &files[0];
        assert_eq!((pdf.name.as_str(), pdf.ext.as_str(), pdf.size_bytes), ("b.pdf", "pdf", 6));
        assert!(pdf.cached && !pdf.has_thumbnail);
        assert_eq!(blobs.read(&pdf.original_rel()).as_deref(), Some(&b"twotwo"[..]));
        assert_eq!(store.get_file(&third).expect("get"), None);
    }

    #[test]
    fn a_rename_keeps_the_id_and_queues_the_row() {
        let (_dir, blobs, mut store) = store();
        let id =
            store.create_file_from_bytes(&blobs, "report.pdf", "application/pdf", b"%PDF").expect("file");
        store.connection().execute("UPDATE files SET dirty = 0", []).expect("clean");

        let renamed = store.rename_file(&id, "Renamed report").expect("rename").expect("still there");
        assert_eq!((renamed.id.as_str(), renamed.name.as_str()), (id.as_str(), "Renamed report"));
        // The blob stays where its extension put it.
        assert_eq!(renamed.ext, "pdf");
        let dirty: i64 = store
            .connection()
            .query_row("SELECT dirty FROM files WHERE id = ?1", [&id], |row| row.get(0))
            .expect("row");
        assert_eq!(dirty, 1);

        store.delete_file(&id).expect("delete");
        assert_eq!(store.rename_file(&id, "again").expect("rename"), None);
    }
}
