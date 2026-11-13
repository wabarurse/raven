use std::process::{Command, Output};

use raven_testkit::TempData;

use crate::BIN;

fn self_test(data_dir: &std::path::Path, env: &[(&str, &str)]) -> Output {
    let mut command = Command::new(BIN);
    command
        .arg("--self-test")
        .env_clear()
        .env("RAVEN_HEADLESS", "1")
        .env("RAVEN_USER_DATA_DIR", data_dir)
        .env("RAVEN_TUI_LOOPBACK_ONLY", "1")
        .stdin(std::process::Stdio::null());
    for (key, value) in env {
        command.env(key, value);
    }
    command.output().expect("the binary runs")
}

#[test]
fn the_self_test_passes_on_an_empty_data_dir_and_leaves_it_clean() {
    let data = TempData::new();
    let output = self_test(data.path(), &[("RAVEN_TEST_API_URL", "http://127.0.0.1:9")]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert!(output.status.success(), "{stdout}\n{}", String::from_utf8_lossy(&output.stderr));
    assert!(stdout.ends_with("self-test passed\n"), "{stdout}");
    for check in ["data dir", "store", "blobs", "settings", "server", "network guard"] {
        let line =
            stdout.lines().find(|line| line.contains(check)).unwrap_or_else(|| panic!("{check}: {stdout}"));
        assert!(line.trim_start().starts_with("ok"), "{line}");
    }
    assert!(stdout.contains("http://127.0.0.1:9 · not contacted"), "{stdout}");
    assert!(!stdout.contains('\x1b'), "plain text, no escape sequences: {stdout:?}");

    // Its scratch files are gone and it wrote no note of its own.
    let left: Vec<String> = std::fs::read_dir(data.path())
        .expect("the data dir can be listed")
        .map(|entry| entry.expect("an entry").file_name().to_string_lossy().into_owned())
        .filter(|name| name.contains("self-test"))
        .collect();
    assert_eq!(left, [] as [&str; 0]);
    if data.db_path().exists() {
        let store = raven_store::Store::open(&data.db_path()).expect("the database opens");
        assert_eq!(store.list_notes().expect("the notes can be read").len(), 0);
    }
}

#[test]
fn the_self_test_fails_loudly_when_the_data_dir_cannot_be_used() {
    let data = TempData::new();
    let file = data.path().join("not-a-directory");
    std::fs::write(&file, "x").expect("a file is written");
    let output = self_test(&file, &[]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    assert_eq!(output.status.code(), Some(1), "{stdout}");
    assert!(stdout.contains("FAIL") && stdout.ends_with("self-test FAILED\n"), "{stdout}");
}
