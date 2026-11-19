//! The ports held to what CodeMirror does: `golden/expected/editor.json` is written by
//! `golden/editor.ts`, which runs the TypeScript originals and CodeMirror's own commands on the
//! documents of `golden/cases/editor.json`. A case is a document with the selection written into
//! it — `¦` a caret, `⟦` the anchor and `⟧` the head of a range.

use serde_json::Value;

use super::scan::is_list_line;
use super::*;

fn golden() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/expected/editor.json"))
        .expect("the golden file parses")
}

fn parse(marked: &str) -> Editor {
    let chars: Vec<char> = marked.chars().collect();
    let position = |mark: char| chars.iter().position(|c| *c == mark);
    let doc: String = chars.iter().filter(|c| !matches!(c, '¦' | '⟦' | '⟧')).collect();
    let selection = match (position('¦'), position('⟦'), position('⟧')) {
        (Some(caret), _, _) => Selection::caret(caret),
        (None, Some(anchor), Some(head)) if anchor < head => Selection { anchor, head: head - 1 },
        (None, Some(anchor), Some(head)) => Selection { anchor: anchor - 1, head },
        _ => panic!("no selection in {marked:?}"),
    };
    let mut editor = Editor::new(&doc);
    // The golden cases are CodeMirror without the app around it: no live preview, no task box.
    editor.set_mode(Mode::Source);
    editor.set_viewport(200, 50);
    editor.set_selection(selection);
    editor
}

fn render(editor: &Editor) -> String {
    let chars: Vec<char> = editor.text().chars().collect();
    let Selection { anchor, head } = editor.selection();
    let mut out = String::new();
    for (at, c) in chars.iter().enumerate() {
        if anchor == head && at == head {
            out.push('¦');
        } else if at == anchor {
            out.push('⟦');
        } else if at == head {
            out.push('⟧');
        }
        out.push(*c);
    }
    if head == chars.len() {
        out.push(if anchor == head { '¦' } else { '⟧' });
    } else if anchor == chars.len() {
        out.push('⟦');
    }
    out
}

/// Runs `action` on every case of `section` and collects the ones that came out different.
fn check(cases: &Value, label: &str, run: impl Fn(&mut Editor)) -> (usize, Vec<String>) {
    let cases = cases.as_array().unwrap_or_else(|| panic!("{label} has cases"));
    let mut failures = Vec::new();
    for case in cases {
        let doc = case["doc"].as_str().expect("doc");
        let expected = case["result"].as_str().expect("result");
        let mut editor = parse(doc);
        run(&mut editor);
        let got = render(&editor);
        if got != expected {
            failures.push(format!("{label}: {doc:?}\n  expected {expected:?}\n       got {got:?}"));
        }
    }
    (cases.len(), failures)
}

fn assert_section(golden: &Value, section: &str, action: Action) {
    let (count, failures) = check(&golden[section], section, |editor| {
        editor.apply(action.clone(), 0);
    });
    assert!(count > 0, "{section} has no cases");
    assert!(
        failures.is_empty(),
        "{} of {count} differ from CodeMirror:\n{}",
        failures.len(),
        failures.join("\n")
    );
}

#[test]
fn the_formatting_commands_do_what_codemirror_does() {
    let golden = golden();
    let mut seen = Vec::new();
    let mut failures = Vec::new();
    for group in golden["format"].as_array().expect("format groups") {
        let name = group["command"].as_str().expect("command");
        let format = Format::ALL
            .into_iter()
            .find(|format| format.name() == name)
            .unwrap_or_else(|| panic!("{name} is ported"));
        seen.push(format);
        let (_, mut failed) = check(&group["cases"], name, |editor| {
            editor.apply(Action::Format(format), 0);
        });
        failures.append(&mut failed);
    }
    assert_eq!(seen.len(), Format::ALL.len(), "every command of formattingCommands.ts has cases");
    assert!(failures.is_empty(), "{} differ from CodeMirror:\n{}", failures.len(), failures.join("\n"));
}

#[test]
fn the_task_shortcut_does_what_codemirror_does() {
    assert_section(&golden(), "task", Action::ToggleTask);
}

#[test]
fn tab_and_shift_tab_do_what_codemirror_does() {
    let golden = golden();
    assert_eq!(golden["indentUnit"], INDENT_UNIT);
    assert_section(&golden, "indent", Action::Indent);
    assert_section(&golden, "dedent", Action::Outdent);
}

#[test]
fn enter_continues_markup_as_codemirror_does() {
    assert_section(&golden(), "enter", Action::Newline);
}

#[test]
fn backspace_takes_markup_away_as_codemirror_does() {
    assert_section(&golden(), "backspace", Action::Backspace);
}

#[test]
fn leaving_a_code_block_does_what_the_desktop_does() {
    assert_section(&golden(), "exitCodeBlock", Action::ExitCodeBlock);
}

#[test]
fn a_typed_fence_is_closed_as_on_the_desktop() {
    let golden = golden();
    let (count, failures) =
        check(&golden["autoCloseFence"], "autoCloseFence", |editor| editor.auto_close_fence(0));
    assert!(count > 0);
    assert!(failures.is_empty(), "{} of {count} differ:\n{}", failures.len(), failures.join("\n"));
}

#[test]
fn bullets_are_hollow_where_the_desktop_draws_them_hollow() {
    let golden = golden();
    for case in golden["hollowBullets"].as_array().expect("cases") {
        let doc = case["doc"].as_str().expect("doc");
        let expected: Vec<usize> = case["result"]
            .as_array()
            .expect("lines")
            .iter()
            .map(|line| line.as_u64().expect("a line") as usize)
            .collect();
        // The desktop marks the line; whether a bullet is then drawn on it is the renderer's
        // business (a task shows its box instead). So the test reads the scanner: an unordered
        // item at an even depth.
        let editor = Editor::new(doc);
        let hollow: Vec<usize> = (0..editor.line_count())
            .filter(|&line| {
                let text = editor.line_text(line);
                let after_quote = text.trim_start().trim_start_matches(['>', ' ']);
                let depth = editor.list_depth(line);
                depth > 0 && depth.is_multiple_of(2) && after_quote.starts_with(['-', '*', '+'])
            })
            .collect();
        assert_eq!(hollow, expected, "{doc:?}");
    }
}

#[test]
fn the_hanging_indent_prefix_and_list_line_test_match_the_typescript() {
    let golden = golden();
    for case in golden["listPrefix"].as_array().expect("cases") {
        let line = case["line"].as_str().expect("line");
        assert_eq!(
            inline::list_prefix_len(line) as u64,
            case["length"].as_u64().expect("length"),
            "{line:?}"
        );
        assert_eq!(is_list_line(line), case["isListLine"].as_bool().expect("isListLine"), "{line:?}");
    }
}
