//! The port held to `shared/ui/src/lib/exportNotePdf.ts`: every expectation here was written by
//! the TypeScript (`tui/golden/exportHtml.ts`), from the cases of `exportNotePdf.test.ts`, from
//! hand-written corners, and from thousands of generated inputs. The HTML is compared as bytes.

use std::sync::Arc;

use serde_json::Value;

use super::*;
use crate::Note;

fn golden() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/expected/exportHtml.json")).expect("golden parses")
}

fn text<'a>(value: &'a Value, key: &str) -> &'a str {
    value[key].as_str().unwrap_or_else(|| panic!("{key} is a string in {value}"))
}

fn list<'a>(value: &'a Value, key: &str) -> &'a [Value] {
    value[key].as_array().unwrap_or_else(|| panic!("{key} is a list"))
}

fn index(notes: &[Value]) -> NoteIndex {
    let notes = notes
        .iter()
        .map(|note| Note {
            id: text(note, "id").to_owned(),
            title: text(note, "title").to_owned(),
            content: text(note, "content").to_owned(),
            is_bookmarked: false,
            is_public: false,
            created_at: String::new(),
            updated_at: String::new(),
        })
        .collect();
    NoteIndex::build(Arc::new(notes))
}

#[test]
fn markdown_to_html_writes_what_the_typescript_writes() {
    let golden = golden();
    let cases = list(&golden, "markdown");
    assert!(cases.len() > 3000, "hand-written and generated cases: {}", cases.len());
    let (mut failures, mut thrown) = (Vec::new(), 0);
    for case in cases {
        let md = text(case, "md");
        let html = markdown_to_html(md, &index(list(case, "notes")), text(case, "sourceId"), &[]);
        // Where the original throws there is nothing to match; the port answers anyway.
        if case.get("throws").is_some() {
            thrown += 1;
        } else if html != text(case, "html") {
            failures.push(format!("{md:?}\n  rust: {html:?}\n    ts: {:?}", text(case, "html")));
        }
    }
    assert!(thrown * 100 < cases.len(), "{thrown} of {} cases throw in the original", cases.len());
    assert!(
        failures.is_empty(),
        "{} of {} differ\n{}",
        failures.len(),
        cases.len(),
        failures.iter().take(20).cloned().collect::<Vec<_>>().join("\n")
    );
}

#[test]
fn build_note_html_writes_the_same_document() {
    let golden = golden();
    let documents = list(&golden, "documents");
    assert!(!documents.is_empty());
    for case in documents {
        let note = &case["note"];
        let html = build_note_html(
            text(note, "id"),
            text(note, "title"),
            text(note, "content"),
            &index(list(case, "notes")),
        );
        assert_eq!(html, text(case, "html"), "{}", text(note, "title"));
    }
}

#[test]
fn sanitize_file_name_matches() {
    let golden = golden();
    let names = list(&golden, "fileNames");
    assert!(!names.is_empty());
    for case in names {
        assert_eq!(
            sanitize_file_name(text(case, "name")),
            text(case, "fileName"),
            "{:?}",
            text(case, "name")
        );
    }
}

#[test]
fn a_file_name_is_never_cut_inside_a_character() {
    // 1 + 40 × 2 UTF-16 units: the original keeps half of the last emoji; a path cannot.
    let name = format!("x{}", "😀".repeat(40));
    assert_eq!(sanitize_file_name(&name), format!("x{}", "😀".repeat(39)));
}

#[test]
fn the_ticket_example_keeps_its_line_break() {
    // WAB-194, as exportNotePdf.test.ts states it.
    let html = build_note_html("n1", "Saved title", "hello1\nhello2", &index(&[]));
    assert!(html.contains("<title>Saved title</title>"));
    assert!(html.contains("<p>hello1<br />hello2</p>"));
    assert!(!html.contains("hello1 hello2"));
}

#[test]
fn math_keeps_its_source() {
    let html = markdown_to_html("Inline $E=mc^2$.\n\n$$\na < b\n$$", &index(&[]), "", &[]);
    assert_eq!(html, "<p>Inline <code>$E=mc^2$</code>.</p>\n<code>$$a &lt; b$$</code>");
}
