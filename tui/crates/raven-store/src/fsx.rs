//! Owner-only files and directories (v2 plan §4): `~/.raven` is 0700 and every file in it 0600,
//! written through a temporary sibling and a rename so a crash mid-write leaves the old file.

use std::io::Write as _;
use std::path::Path;

use crate::{Result, io_error};

#[cfg(unix)]
fn owner_only_file(options: &mut std::fs::OpenOptions) {
    use std::os::unix::fs::OpenOptionsExt as _;
    options.mode(0o600);
}

#[cfg(not(unix))]
fn owner_only_file(_: &mut std::fs::OpenOptions) {}

/// Creates `dir` (and missing parents) with mode 0700. An existing directory is left as it is.
pub fn create_dir_owner_only(dir: &Path) -> Result<()> {
    let mut builder = std::fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt as _;
        builder.mode(0o700);
    }
    builder.create(dir).map_err(io_error(dir))
}

/// Writes `bytes` to `path` with mode 0600: an owner-only temporary sibling, flushed to disk,
/// renamed over the old file. The bytes are never on disk with wider permissions.
pub fn write_owner_only(path: &Path, bytes: &[u8]) -> Result<()> {
    let name = path.file_name().map(|name| name.to_string_lossy().into_owned()).unwrap_or_default();
    let temp = path.with_file_name(format!(".{name}.tmp-{}", std::process::id()));
    let _ = std::fs::remove_file(&temp);
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    owner_only_file(&mut options);
    let mut file = options.open(&temp).map_err(io_error(&temp))?;
    file.write_all(bytes).map_err(io_error(&temp))?;
    file.sync_all().map_err(io_error(&temp))?;
    drop(file);
    std::fs::rename(&temp, path).map_err(io_error(path))
}

/// Creates `path` with `bytes` and mode 0600 only if nothing is there. `Ok(false)`: it existed.
pub fn create_owner_only(path: &Path, bytes: &[u8]) -> Result<bool> {
    if path.exists() {
        return Ok(false);
    }
    write_owner_only(path, bytes)?;
    Ok(true)
}

/// Narrows a file (or, with `dir`, a directory) that someone widened back to 0600 / 0700.
/// `Ok(true)` when it had to.
#[cfg(unix)]
pub fn tighten(path: &Path, dir: bool) -> std::io::Result<bool> {
    use std::os::unix::fs::PermissionsExt as _;
    let mode = std::fs::metadata(path)?.permissions().mode();
    if mode & 0o077 == 0 {
        return Ok(false);
    }
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(if dir { 0o700 } else { 0o600 }))?;
    Ok(true)
}

#[cfg(not(unix))]
pub fn tighten(_: &Path, _: bool) -> std::io::Result<bool> {
    Ok(false)
}

/// The permission bits of `path` (tests and the self-test).
#[cfg(unix)]
pub fn mode(path: &Path) -> Option<u32> {
    use std::os::unix::fs::PermissionsExt as _;
    std::fs::metadata(path).ok().map(|meta| meta.permissions().mode() & 0o777)
}

#[cfg(not(unix))]
pub fn mode(_: &Path) -> Option<u32> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn files_are_owner_only_and_writes_replace_whole() {
        let dir = tempfile::tempdir().expect("temp dir");
        let nested = dir.path().join("a/b");
        create_dir_owner_only(&nested).expect("creates");
        assert_eq!(mode(&nested), Some(0o700));
        let file = nested.join("f");
        assert!(create_owner_only(&file, b"one").expect("creates"));
        assert!(!create_owner_only(&file, b"two").expect("exists"), "never overwrites");
        assert_eq!(std::fs::read(&file).expect("reads"), b"one");
        write_owner_only(&file, b"three").expect("writes");
        assert_eq!(std::fs::read(&file).expect("reads"), b"three");
        assert_eq!(mode(&file), Some(0o600));
        assert_eq!(std::fs::read_dir(&nested).expect("lists").count(), 1, "no temp file left");
    }

    #[cfg(unix)]
    #[test]
    fn a_widened_file_is_narrowed_once() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = tempfile::tempdir().expect("temp dir");
        let file = dir.path().join("f");
        std::fs::write(&file, "x").expect("writes");
        std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).expect("chmod");
        assert!(tighten(&file, false).expect("tightens"));
        assert_eq!(mode(&file), Some(0o600));
        assert!(!tighten(&file, false).expect("already tight"));
    }
}
