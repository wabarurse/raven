//! The local blob cache: attachment bytes under the data dir, in the server's key layout
//! (`files/{id}/original.<ext>`, `files/{id}/thumbnail.png`) — the same layout and the same
//! path rule as the desktop's `blobs.rs`. Plus the file rows that point at them: ports of
//! `originalRel`, `thumbnailRel` and `createFileFromBytes` in `local/repo.ts`.

use std::path::{Component, Path, PathBuf};

use rusqlite::params;

use crate::{Result, Store, io_error};

/// `files/{id}/original.<ext>`; an empty extension is `bin`.
pub fn original_rel(id: &str, ext: &str) -> String {
    format!("files/{id}/original.{}", if ext.is_empty() { "bin" } else { ext })
}

pub fn thumbnail_rel(id: &str) -> String {
    format!("files/{id}/thumbnail.png")
}

/// The extension a file name gives its blob: lowercase, 1–8 letters or digits, else `bin`.
pub fn extension_of(name: &str) -> String {
    let ext = match name.rfind('.') {
        Some(dot) if dot + 1 < name.len() => name[dot + 1..].to_lowercase(),
        _ => return "bin".to_owned(),
    };
    let plain =
        (1..=8).contains(&ext.len()) && ext.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit());
    if plain { ext } else { "bin".to_owned() }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BlobDir {
    root: PathBuf,
}

impl BlobDir {
    pub fn new(root: PathBuf) -> Self {
        Self { root }
    }

    pub fn root(&self) -> &Path {
        &self.root
    }

    /// Where `rel` lives. Only plain path components are kept, so no `rel` can name a file
    /// outside the blob dir (the desktop's rule).
    pub fn path(&self, rel: &str) -> PathBuf {
        let mut path = self.root.clone();
        for part in Path::new(rel).components() {
            if let Component::Normal(part) = part {
                path.push(part);
            }
        }
        path
    }

    pub fn has(&self, rel: &str) -> bool {
        self.path(rel).is_file()
    }

    pub fn read(&self, rel: &str) -> Option<Vec<u8>> {
        std::fs::read(self.path(rel)).ok()
    }

    /// Writes through a temporary sibling, so a half-written download is never taken for a blob.
    pub fn write(&self, rel: &str, bytes: &[u8]) -> Result<()> {
        let path = self.path(rel);
        if let Some(parent) = path.parent() {
            std::fs::create_dir_all(parent).map_err(io_error(parent))?;
        }
        // Another app on this data dir may write the same blob: each writes its own temp file.
        let temp = path.with_extension(format!("part-{}", std::process::id()));
        std::fs::write(&temp, bytes).map_err(io_error(&temp))?;
        std::fs::rename(&temp, &path).map_err(io_error(&path))
    }

    /// Removes a blob; one that is already gone is not an error.
    pub fn remove(&self, rel: &str) -> Result<()> {
        let path = self.path(rel);
        match std::fs::remove_file(&path) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(io_error(&path)(error)),
            _ => Ok(()),
        }
    }
}

impl Store {
    /// A file made on this device: the bytes go into the cache and a row is queued for upload
    /// (`dirty = 1`, `blob_dirty = 1`). Returns the new id.
    pub fn create_file_from_bytes(
        &mut self,
        blobs: &BlobDir,
        name: &str,
        mime_type: &str,
        bytes: &[u8],
    ) -> Result<String> {
        let id = uuid::Uuid::new_v4().to_string();
        let ext = extension_of(name);
        let ts = self.now_iso();
        blobs.write(&original_rel(&id, &ext), bytes)?;
        let mime = if mime_type.is_empty() { "application/octet-stream" } else { mime_type };
        self.connection().execute(
            "INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty) \
             VALUES (?1, ?2, ?3, ?4, ?5, 0, 0, 0, 1, ?6, ?6, 1, 1)",
            params![id, name, ext, mime, bytes.len() as i64, ts],
        )?;
        Ok(id)
    }

    /// Moves a file to the trash.
    pub fn delete_file(&mut self, id: &str) -> Result<()> {
        let ts = self.now_iso();
        self.connection().execute(
            "UPDATE files SET is_deleted = 1, updated_at = ?1, dirty = 1 WHERE id = ?2",
            params![ts, id],
        )?;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn blobs() -> (tempfile::TempDir, BlobDir) {
        let dir = tempfile::tempdir().expect("temp dir");
        let blobs = BlobDir::new(dir.path().join("blobs"));
        (dir, blobs)
    }

    /// The cases of the desktop's `blobs.rs` tests.
    #[test]
    fn a_rel_path_cannot_leave_the_blob_dir() {
        let (_dir, blobs) = blobs();
        assert_eq!(blobs.path("../../etc/passwd"), blobs.root().join("etc/passwd"));
        assert_eq!(blobs.path("/abs/x.png"), blobs.root().join("abs/x.png"));
        assert_eq!(blobs.path("files/a/./original.png"), blobs.root().join("files/a/original.png"));
    }

    #[test]
    fn bytes_round_trip_and_removing_twice_is_fine() {
        let (_dir, blobs) = blobs();
        let rel = original_rel("1", "png");
        assert!(!blobs.has(&rel));
        assert_eq!(blobs.read(&rel), None);
        blobs.write(&rel, b"png").expect("writes");
        assert!(blobs.has(&rel));
        assert_eq!(blobs.read(&rel).as_deref(), Some(&b"png"[..]));
        assert!(!blobs.path(&rel).with_extension("part").exists());
        blobs.remove(&rel).expect("removes");
        blobs.remove(&rel).expect("removes again");
        assert!(!blobs.has(&rel));
    }

    #[test]
    fn the_key_layout_and_extensions_match_the_typescript() {
        assert_eq!(original_rel("abc", "pdf"), "files/abc/original.pdf");
        assert_eq!(original_rel("abc", ""), "files/abc/original.bin");
        assert_eq!(thumbnail_rel("abc"), "files/abc/thumbnail.png");
        for (name, ext) in [
            ("photo.PNG", "png"),
            ("archive.tar.gz", "gz"),
            ("no-extension", "bin"),
            ("trailing.", "bin"),
            ("weird.p-g", "bin"),
            ("long.abcdefghi", "bin"),
            (".hidden", "hidden"),
        ] {
            assert_eq!(extension_of(name), ext, "{name}");
        }
    }

    #[test]
    fn a_file_made_here_is_cached_and_queued_for_upload() {
        let (_dir, blobs) = blobs();
        let mut store = Store::open_in_memory().expect("opens");
        let id = store.create_file_from_bytes(&blobs, "scan.PDF", "", b"%PDF-1.7").expect("creates");
        assert_eq!(blobs.read(&original_rel(&id, "pdf")).as_deref(), Some(&b"%PDF-1.7"[..]));
        let row: (String, String, i64, i64, i64, i64) = store
            .connection()
            .query_row(
                "SELECT ext, mime_type, size_bytes, storage_cached, dirty, blob_dirty FROM files WHERE id = ?1",
                [&id],
                |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?, row.get(5)?)),
            )
            .expect("the row is there");
        assert_eq!(row, ("pdf".to_owned(), "application/octet-stream".to_owned(), 8, 1, 1, 1));

        store.delete_file(&id).expect("deletes");
        let deleted: i64 = store
            .connection()
            .query_row("SELECT is_deleted FROM files WHERE id = ?1", [&id], |row| row.get(0))
            .expect("the row is there");
        assert_eq!(deleted, 1);
    }
}
