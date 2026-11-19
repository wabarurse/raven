//! Phase 6's blocks under the P4 budgets (plan §6 P6): a 10 000-line note full of links,
//! tables, note embeds and foldable sections must still keep a keystroke within 4 ms (p99) and
//! a frame within 2 ms (average), with folds present.

use std::time::Instant;

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::NOTE;

use super::support::Harness;
use super::{HEADROOM, Timings, keystrokes, ms, release_only, report};

/// Every sixteen lines: a heading, prose with three kinds of link and a bare address, a table
/// with a link in a cell, a note embed, a nested list with a link to a missing note, a task
/// and a quote.
fn rich_note(lines: usize) -> String {
    let mut text = String::new();
    for n in 0..lines {
        let line = match n % 16 {
            0 => format!("## section {n}"),
            2 => format!(
                "Line {n} links [[wiki link]], [the docs](https://example.com/docs/{n}) and \
                 https://example.com/bare/{n}, long enough to wrap at most widths."
            ),
            3 => "| name | link | note |".to_owned(),
            4 => "| --- | :---: | ---: |".to_owned(),
            5 => format!("| cell {n} | [[Plan]] | **bold** |"),
            6 => "| more | two | three |".to_owned(),
            8 => "![[Plan]]".to_owned(),
            10 => format!("- item {n}"),
            11 => "    - nested [[Missing note]]".to_owned(),
            12 => "- [ ] a task".to_owned(),
            14 => format!("> quote {n}"),
            _ => String::new(),
        };
        text.push_str(&line);
        text.push('\n');
    }
    text
}

const PLAN: &str = "plan text with [[wiki link]]\n\n- one\n- two\n\n| a | b |\n| --- | --- |\n| 1 | 2 |";

fn harness() -> Harness {
    let text = rich_note(10_000);
    let mut harness = Harness::with_notes(200, 60, &[("long", &text), ("Plan", PLAN), ("wiki link", "x")]);
    harness.open("long");
    harness.app.set_focus(NOTE);
    harness.draw();
    harness
}

fn line_of(harness: &Harness) -> usize {
    let editor = &harness.app.note.as_ref().expect("open").editor;
    editor.rope().char_to_line(editor.selection().head)
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn links_tables_embeds_and_folds_keystrokes_in_a_10_000_line_note() {
    release_only();
    let mut harness = harness();
    for _ in 0..90 {
        harness.key(KeyCode::PageDown);
    }
    println!("links, tables, embeds, folds — 10 000 lines, 200x60, keystroke to frame (budget 4 ms p99):");

    // Through every kind of block: into and out of tables, onto embeds, over links.
    let moving = keystrokes(&mut harness, 3000, |harness, n| {
        harness.key(if n % 80 < 40 { KeyCode::Down } else { KeyCode::Up });
    });
    report("moving the caret through tables, embeds and links", &moving);

    // Typing in a table cell: the column widths follow the text.
    while line_of(&harness) % 16 != 5 {
        harness.key(KeyCode::Down);
    }
    // Insert mode: the table is source while the cursor is in it (v2 §2).
    harness.vim("A");
    let cell = keystrokes(&mut harness, 2000, |harness, n| {
        if n % 20 == 19 {
            for _ in 0..19 {
                harness.key(KeyCode::Backspace);
            }
        } else {
            harness.key(KeyCode::Char(b"cell words"[n % 10] as char));
        }
    });
    report("typing in a table cell (the source; aligned on Esc)", &cell);
    harness.key(KeyCode::Esc);

    // Typing a link: `[[` opens the completion list, ranked on every key.
    harness.key(KeyCode::Down);
    while line_of(&harness) % 16 != 2 {
        harness.key(KeyCode::Down);
    }
    harness.vim("A");
    let linking = keystrokes(&mut harness, 1200, |harness, n| match n % 12 {
        0 | 1 => harness.key(KeyCode::Char('[')),
        2..=6 => harness.key(KeyCode::Char(b"wiki "[n % 12 - 2] as char)),
        // Esc closes the list (Insert mode stays).
        7 => harness.key(KeyCode::Esc),
        _ => harness.key(KeyCode::Backspace),
    });
    // Esc twice: the list (if open), then Insert mode.
    harness.vim("<Esc><Esc>");
    assert_eq!(harness.mode(), "NORMAL");
    report("typing [[ and a name (completion ranked per key)", &linking);

    // Fold everything, then unfold everything: 625 sections each time.
    let fold_all = keystrokes(&mut harness, 200, |harness, n| {
        harness.vim(if n.is_multiple_of(2) { "zM" } else { "zR" });
    });
    report("fold all / unfold all (625 sections)", &fold_all);

    // With every other section folded: moving and typing between folds.
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    for section in 0..625usize {
        if section.is_multiple_of(2) {
            harness.vim("zc");
        }
        harness.key(KeyCode::Down);
        while !line_of(&harness).is_multiple_of(16) && line_of(&harness) + 1 < 10_000 {
            harness.key(KeyCode::Down);
        }
    }
    let folds = harness.app.note.as_ref().expect("open").editor.folds().len();
    assert!(folds >= 300, "{folds} folds");
    let between = keystrokes(&mut harness, 3000, |harness, n| match n % 6 {
        0 | 1 => harness.key(KeyCode::Up),
        // `ix<Esc>` (one sample) types and leaves Insert mode; `x` deletes it.
        2 => harness.vim("ix<Esc>"),
        3 => harness.key(KeyCode::Char('x')),
        _ => harness.key(KeyCode::Down),
    });
    report(&format!("moving and typing among {folds} folds"), &between);

    for (what, timings) in [
        ("moving", &moving),
        ("cell", &cell),
        ("linking", &linking),
        ("fold all", &fold_all),
        ("between", &between),
    ] {
        assert!(timings.percentile(0.99) <= 4.0 * HEADROOM, "{what}");
    }
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn a_full_frame_with_links_tables_embeds_and_folds() {
    release_only();
    println!(
        "full frame while paging through 10 000 lines of links, tables and embeds, 200x60 (budget 2 ms average):"
    );
    for (name, fold) in [("live preview", false), ("live preview, every section folded", true)] {
        let mut harness = harness();
        if fold {
            harness.vim("zM");
            assert!(harness.app.note.as_ref().expect("open").editor.folds().len() >= 600);
        }
        harness.draw();
        let mut samples = Vec::new();
        for n in 0..1500 {
            harness.key(if n % 300 < 160 { KeyCode::PageDown } else { KeyCode::PageUp });
            let began = Instant::now();
            harness.draw();
            samples.push(ms(began.elapsed()));
        }
        let timings = Timings::of(samples);
        report(name, &timings);
        assert!(timings.average() <= 2.0 * HEADROOM, "{name}");
    }
}
