//! The engine held to the real vim: `golden/vim.mjs` typed every case of `golden/cases/vim.json`
//! into `/usr/bin/vim` and wrote what it ended with to `golden/expected/vim.json`; here the same
//! keys go through [`Vim`] and must end with the same buffer, cursor and registers. A case marked
//! `differs` is an intentional difference: it is checked against its `ours`.

use serde_json::{Map, Value, json};

use super::*;

const REGISTERS: &str = "\"0123456789abcdefghijklmnopqrstuvwxyz-/";

fn cases() -> Vec<Value> {
    let v: Value =
        serde_json::from_str(include_str!("../../../../../../tui/golden/cases/vim.json")).expect("cases parse");
    v["cases"].as_array().expect("cases").clone()
}

fn expected() -> Vec<Value> {
    let v: Value =
        serde_json::from_str(include_str!("../../../../../../tui/golden/expected/vim.json")).expect("expected parses");
    v["cases"].as_array().expect("cases").clone()
}

/// Runs one case through the engine: the buffer with `¦` at the cursor, and the registers.
pub(super) fn run_case(text: &str, keys: &str) -> (String, Map<String, Value>) {
    let at = text.find('¦').expect("¦ in case");
    let before = &text[..at];
    let plain = text.replacen('¦', "", 1);
    let mut buf = TextBuffer::new(&plain);
    let mut vim = Vim::default();
    vim.set_cursor_offset(&buf, before.chars().count());
    vim.feed_keys(&mut buf, &parse_keys(keys));
    // An insert left open at the end of the keys ends as vim's feedkeys ends it.
    if matches!(vim.mode(), ModeView::Insert | ModeView::Replace) {
        vim.feed(&mut buf, Key::Esc);
    }
    let offset = vim.cursor_offset(&buf);
    let out: String = buf.text();
    let mut marked: String = out.chars().take(offset).collect();
    marked.push('¦');
    marked.extend(out.chars().skip(offset));
    let mut regs = Map::new();
    for name in REGISTERS.chars() {
        if let Some(r) = vim.register(name)
            && !r.text.is_empty()
        {
            regs.insert(name.to_string(), json!([r.text, r.kind.vim_type()]));
        }
    }
    (marked, regs)
}

#[test]
fn engine_matches_real_vim() {
    let cases = cases();
    let expected = expected();
    assert_eq!(
        cases.len(),
        expected.len(),
        "golden/expected/vim.json is stale: run `node tui/golden/run.mjs --write`"
    );
    assert!(cases.len() >= 300, "the golden needs at least 300 cases, has {}", cases.len());
    let mut failures = Vec::new();
    for (case, want) in cases.iter().zip(&expected) {
        let name = case["name"].as_str().expect("name");
        assert_eq!(want["name"].as_str(), Some(name), "expected/vim.json is out of order");
        let (text, regs) =
            run_case(case["text"].as_str().expect("text"), case["keys"].as_str().expect("keys"));
        let got = json!({ "text": text, "regs": regs });
        let want = if case.get("differs").is_some() {
            let ours = &case["ours"];
            // Only what the case states: the text, and the registers when it names them.
            match ours.get("regs") {
                Some(r) => json!({ "text": ours["text"], "regs": r }),
                None => json!({ "text": ours["text"], "regs": got["regs"] }),
            }
        } else {
            json!({ "text": want["text"], "regs": want["regs"] })
        };
        if got != want {
            failures.push(format!(
                "{name} [{}]\n   got: {got}\n  want: {want}",
                case["keys"].as_str().unwrap_or("")
            ));
        }
    }
    assert!(
        failures.is_empty(),
        "{} of {} cases differ from vim:\n{}",
        failures.len(),
        cases.len(),
        failures.join("\n")
    );
}

#[test]
fn every_difference_is_listed() {
    for case in cases() {
        if let Some(reason) = case.get("differs") {
            let key = reason.as_str().expect("reason");
            assert!(
                DIFFERENCES.iter().any(|(k, _)| *k == key),
                "case {} differs for {key:?}, which DIFFERENCES does not list",
                case["name"]
            );
        }
    }
}
