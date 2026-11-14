//! `desktop/e2e/heading-links.spec.ts` (K1, K3): `[[Note#Heading]]` shows the note and its
//! section, and following it opens the note with the caret on the heading, scrolled to it.
//!
//! The links are followed from the one note pane and the source note is opened again from the
//! list in between; the spec's last step — a link followed in the split pane opens there, the
//! main tab stays — is `a_link_followed_in_the_split_pane_opens_there` (P11; P6 left it).

use crossterm::event::{KeyCode, KeyModifiers};

use crate::support::Harness;

const HEADINGS: [(&str, &str); 3] =
    [("Overview", "# Overview"), ("Plan", "## **Plan**"), ("Use Cmd K", "### Use `Cmd K`")];

fn target_body() -> String {
    format!(
        "{}# Overview\n\nTop checkpoint.\n\n{}## **Plan**\n\nSecond checkpoint.\n\n{}### Use `Cmd K`\n\nThird checkpoint.",
        "Introductory paragraph.\n\n".repeat(60),
        "More detail.\n\n".repeat(30),
        "Further detail.\n\n".repeat(30),
    )
}

fn source_body() -> String {
    let links: Vec<String> =
        HEADINGS.iter().map(|(label, _)| format!("[[Heading target#{label}]]")).collect();
    format!(
        "{}\n\n[[#Local checkpoint]]\n\n[[Missing heading|bad]]\n\n{}## Local checkpoint\n\nHere.",
        links.join("\n\n"),
        "Local prose.\n\n".repeat(50),
    )
}

fn open_id(harness: &Harness) -> &str {
    &harness.app.note.as_ref().expect("a note is open").id
}

#[test]
fn heading_links_show_their_section_and_open_the_correct_position() {
    let (source, target) = (source_body(), target_body());
    let mut harness =
        Harness::with_notes(120, 40, &[("Heading source", &source), ("Heading target", &target)]);
    harness.open("Heading source");
    let source_id = open_id(&harness).to_owned();
    harness.ctrl('e');
    assert!(harness.screen().contains("reading"));

    for (label, marker) in HEADINGS {
        // The link reads `note › section`, once.
        let shown = format!("Heading target › {label}");
        assert_eq!(harness.count(&shown), 1, "{shown}");
        let (x, y) = harness.cell_of(&shown);
        harness.click(x + 2, y);
        assert_ne!(open_id(&harness), source_id, "{label}: the target note is open");
        assert_eq!(harness.app.note.as_ref().expect("open").title, "Heading target");
        assert_eq!(harness.caret(), target.find(marker).expect("the heading is in the note"), "{label}");
        // Scrolled: the note's first lines are gone and the heading's text is on screen.
        let rows = harness.editor_rows();
        assert_ne!(rows[0], "Introductory paragraph.", "{label}: the pane scrolled");
        // The heading is the pane's first row (the caret is on it, so it shows its source) —
        // or as near to it as the end of the note allows, for the last one.
        let row = rows.iter().position(|row| row == marker).expect("the heading is on screen");
        assert!(row == 0 || label == "Use Cmd K", "{label}: on row {row}");
        harness.open("Heading source");
        harness.ctrl('e');
        // The mode is kept per note: the source is in reading view again.
        if !harness.screen().contains("reading") {
            harness.ctrl('e');
        }
    }

    // A link to a heading of the note itself reads as the section alone and moves the caret there.
    let (x, y) = harness.cell_of("Local checkpoint");
    harness.click(x + 2, y);
    assert_eq!(open_id(&harness), source_id);
    assert_eq!(harness.caret(), source.find("## Local checkpoint").expect("the heading"));
    assert!(harness.editor_rows().iter().any(|row| row.contains("Here.")));
}

#[test]
fn a_link_to_a_missing_note_or_section_is_dimmed_and_says_why_it_leads_nowhere() {
    let mut harness = Harness::with_notes(
        120,
        40,
        &[
            ("source", "intro\n[[target#Nope]]\n[[target#Plan]]\n[[Missing heading|bad]]\n"),
            ("target", "# Plan\n\ntext"),
        ],
    );
    harness.open("source");
    let muted = harness.app.theme.muted;
    let accent = harness.app.theme.accent;
    let (x, y) = harness.cell_of("target › Nope");
    assert_eq!(harness.style_at(x, y).fg, Some(muted), "a section that is not there is dimmed");
    let (x, y) = harness.cell_of("target › Plan");
    assert_eq!(harness.style_at(x, y).fg, Some(accent));
    let (bad_x, bad_y) = harness.cell_of("bad");
    assert_eq!(harness.style_at(bad_x, bad_y).fg, Some(muted), "a note that is not there is dimmed");

    // Following the first says why; nothing is opened or made.
    let (x, y) = harness.cell_of("target › Nope");
    harness.click(x + 1, y);
    assert_eq!(harness.app.note.as_ref().expect("open").title, "source");
    assert_eq!(harness.app.notice.as_deref(), Some("section “Nope” was not found in “target”."));
    assert_eq!(harness.titles().len(), 2);

    // Alt-Enter with the caret on a link follows it as a click does.
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Right);
    harness.chord(KeyCode::Enter, KeyModifiers::ALT);
    assert_eq!(harness.app.note.as_ref().expect("open").title, "target");
    assert_eq!(harness.caret(), 0);
}

/// The spec's last step: note options → split right, the split's note picker → "Heading source
/// split", then the link "Heading target › Plan" in the split pane. The main pane keeps its tab
/// (still the active one), the split pane shows the target with the caret on `## **Plan**`.
#[test]
fn a_link_followed_in_the_split_pane_opens_there() {
    let (source, target) = (source_body(), target_body());
    let mut harness = Harness::with_notes(
        160,
        40,
        &[("Heading source", &source), ("Heading target", &target), ("Heading source split", &source)],
    );
    harness.open("Heading source");
    let source_id = open_id(&harness).to_owned();
    harness.alt('m');
    harness.choose("split right");
    let bar = harness.app.layout().split_bar.expect("the split pane has a header");
    harness.click(bar.x + 2, bar.y);
    harness.choose("Heading source split");
    assert_eq!(harness.split_note().as_deref(), Some("Heading source split"));

    // The keyboard goes to the split pane with a press in it; the caret leaves the link's line
    // so the link is rendered, then a press on it follows it.
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    let other = harness.app.layout().note;
    let screen = harness.screen();
    let (x, y) = screen
        .lines()
        .enumerate()
        .find_map(|(y, line)| {
            let at = line.find("Heading target › Plan")?;
            let x = line[..at].chars().count() as u16;
            (x >= other.x).then_some((x, y as u16))
        })
        .unwrap_or_else(|| panic!("the split pane shows the link: {screen}"));
    harness.click(x + 2, y);

    assert_eq!(harness.active_tab().as_deref(), Some("Heading source"), "the main tab stays selected");
    assert_eq!(harness.split_note().as_deref(), Some("Heading target"), "the split shows the target");
    assert!(harness.app.shell.in_split, "the keyboard stays in the split pane");
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("Heading target"));
    assert_eq!(harness.caret(), target.find("## **Plan**").expect("the heading"));
    // The main pane still holds the source note.
    let main = harness.app.shell.other.as_ref().expect("the main pane's note");
    assert_eq!(main.id, source_id);
}
