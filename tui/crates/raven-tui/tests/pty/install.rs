//! P11: `make install-tui` — the target itself, run into a temp prefix with a temp `HOME`
//! (never the real one), installing this test run's binary instead of building one
//! (`RAVEN_TUI_INSTALL_FROM`). It writes one executable file and nothing else: no data dir,
//! no settings, nothing in the home directory but what was asked.

use std::path::{Path, PathBuf};
use std::process::Command;

use crate::BIN;

fn files_under(root: &Path) -> Vec<PathBuf> {
    let mut found = Vec::new();
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.is_dir() {
                stack.push(path);
            } else {
                found.push(path.strip_prefix(root).expect("under the root").to_path_buf());
            }
        }
    }
    found.sort();
    found
}

#[cfg(unix)]
#[test]
fn make_install_tui_puts_one_binary_in_bindir_and_touches_nothing_else() {
    use std::os::unix::fs::PermissionsExt as _;
    let repo = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../..");
    let home = tempfile::tempdir().expect("a temp home");
    let run = |bindir: Option<&str>| {
        let mut make = Command::new("make");
        make.arg("-s").arg("-C").arg(&repo).arg("install-tui");
        if let Some(bindir) = bindir {
            make.arg(format!("BINDIR={bindir}"));
        }
        let output = make
            .env("HOME", home.path())
            .env("PATH", "/usr/bin:/bin")
            .env("RAVEN_TUI_INSTALL_FROM", BIN)
            .env_remove("XDG_DATA_HOME")
            .env_remove("RAVEN_USER_DATA_DIR")
            .output()
            .expect("make runs");
        assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
        String::from_utf8_lossy(&output.stdout).into_owned()
    };

    // The default: ~/.local/bin, said out loud, with a note when it is not on PATH.
    let said = run(None);
    let installed = home.path().join(".local/bin/raven-tui");
    assert!(said.contains(&format!("at {}", installed.display())), "{said}");
    assert!(said.contains("is not on your PATH"), "{said}");
    assert_eq!(files_under(home.path()), [PathBuf::from(".local/bin/raven-tui")], "one file, nothing else");
    let mode = std::fs::metadata(&installed).expect("installed").permissions().mode();
    assert_eq!(mode & 0o777, 0o755);
    assert_eq!(std::fs::read(&installed).expect("read"), std::fs::read(BIN).expect("read"));
    let version = Command::new(&installed).arg("--version").output().expect("it runs");
    assert!(String::from_utf8_lossy(&version.stdout).starts_with("raven-tui "), "{version:?}");

    // Again, into another directory given as BINDIR (with `~`): replaced or added, never more.
    let said = run(Some("~/bin"));
    assert!(said.contains(&format!("at {}", home.path().join("bin/raven-tui").display())), "{said}");
    run(None);
    assert_eq!(
        files_under(home.path()),
        [PathBuf::from(".local/bin/raven-tui"), PathBuf::from("bin/raven-tui")],
        "no data dir, no settings, no leftovers of the atomic replace"
    );
}
