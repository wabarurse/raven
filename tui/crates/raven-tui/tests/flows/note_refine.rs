//! `desktop/e2e/note-refine.spec.ts`: ✦ refine turns a note's rough text into formatted markdown
//! with Claude Haiku over the user's API key. The spec scripts a model in the page; here the
//! real refine thread talks to a fake Anthropic API on loopback (`raven_testkit::FakeAnthropic`
//! — no test reaches the real one). Its five scenarios, in order: settings → refine (save a
//! key, check it, a key that is refused, remove it), a refine without a key, the in-place
//! shimmer and a refine that keeps running while another note is worked on, the result landing
//! in the note with revert, one call per refine with the rules as the system message, and a
//! highlighted selection refining on its own.
//!
//! What a terminal adds: the key is drawn as bullets and kept in a file only its owner can
//! read, `ANTHROPIC_API_KEY` supplies it for a run without being stored, a run under the
//! loopback guard cannot reach `api.anthropic.com`, the bar's keys (Esc, Alt-u), and what the
//! refine cost on the bar.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_core::editor::Mode;
use raven_core::refine::{REFINE_SYSTEM_PROMPT, RefineState};
use raven_store::Secret;
use raven_store::token::TokenStore as _;
use raven_testkit::FakeAnthropic;
use raven_tui::refine::{HIGHLIGHT_MORE, TAB_BUSY, TAB_DONE, WRITE_FIRST};
use raven_tui::refine_worker::RefineRequest;
use raven_tui::screens::settings::{Item, REFINE_KEY_FROM_ENV};
use raven_tui::screens::strip;

use crate::support::Harness;

const ROUGH: &str = "met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings";
const REFINED: &str = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
/// What lands in the note: `polishMarkdown` puts a separator between the main sections and drops
/// the blank lines, and a lowercase note stays lowercase.
const KEPT: &str = "## roadmap meeting with sam\n- we need to ship **sync** first.\n---\n## to do\n- [ ] ask jess about settings.\n";
const READY: &str = "ready · claude haiku 5.5 through your api key";
const CHECKING: &str = "checking your api key…";
const NO_KEY: &str = "add your anthropic api key in settings → refine.";

/// A device that already has a key (the spec's `installed: true`).
fn with_key(notes: &[(&str, &str)], anthropic: &FakeAnthropic) -> Harness {
    let mut harness = Harness::with_notes(120, 40, notes);
    harness.refine_key_store().save(&Secret::new("sk-ant-scripted")).expect("the key is stored");
    harness.connect_refine(Some(anthropic), None);
    harness
}

fn focus(harness: &mut Harness, item: Item) {
    for _ in 0..12 {
        if harness.app.settings.focus == item {
            return;
        }
        harness.key(KeyCode::Tab);
    }
    panic!("{item:?} never took the focus:\n{}", harness.screen());
}

/// The refine bar of the note with the keyboard.
fn bar(harness: &Harness) -> Option<strip::Bar> {
    let open = harness.app.note.as_ref()?;
    strip::bar(&harness.app, open)
}

fn bar_text(harness: &Harness) -> String {
    bar(harness).map(|bar| bar.text).unwrap_or_default()
}

fn refined(harness: &mut Harness) {
    harness.refine_until("the refine to land", |harness| bar_text(harness) == strip::REFINED);
}

/// The rows of the note's text that shimmer, as drawn: their text, top to bottom.
fn shimmering(harness: &mut Harness) -> Vec<String> {
    harness.draw();
    let area = harness.text_area();
    let plain = harness.app.theme.bg;
    let rows = harness.editor_rows();
    let mut lit = Vec::new();
    for (index, text) in rows.into_iter().enumerate() {
        let y = area.y + index as u16;
        if !text.trim().is_empty() && harness.style_at(area.x, y).bg != Some(plain) {
            lit.push(text.trim_end().to_owned());
        }
    }
    lit
}

/// The files of the data dir that hold `needle`.
fn files_holding(harness: &Harness, needle: &str) -> Vec<std::path::PathBuf> {
    let needle = needle.as_bytes();
    std::fs::read_dir(harness.data.path())
        .expect("the data dir is read")
        .filter_map(|entry| entry.ok())
        .map(|entry| entry.path())
        .filter(|path| path.is_file())
        .filter(|path| {
            std::fs::read(path).is_ok_and(|bytes| bytes.windows(needle.len()).any(|window| window == needle))
        })
        .collect()
}

fn stored(harness: &Harness, title: &str) -> String {
    harness.stored(title).unwrap_or_else(|| panic!("{title:?} is not stored"))
}

#[test]
fn settings_refine_takes_an_api_key_checks_it_refuses_a_bad_one_and_can_forget_it() {
    let anthropic = FakeAnthropic::start();
    anthropic.refuse_key("sk-ant-bad");
    anthropic.hold();
    let mut harness = Harness::new(120, 40);
    harness.connect_refine(Some(&anthropic), None);

    harness.key(KeyCode::F(2));
    assert!(harness.screen().contains("no api key yet"), "{}", harness.screen());
    assert!(harness.screen().contains("anthropic api key"));
    // "save" is disabled until something is typed.
    assert!(!raven_tui::screens::settings::enabled(&harness.app, Item::SaveKey));

    // A key that Anthropic refuses: the status says so, the field stays.
    focus(&mut harness, Item::RefineKey);
    harness.type_text("sk-ant-bad");
    // A password field: one bullet per character, never the text.
    assert!(harness.screen().contains(&"•".repeat(10)), "{}", harness.screen());
    assert!(!harness.screen().contains("sk-ant-bad"));
    harness.key(KeyCode::Enter);
    harness.refine_until("the key check to start", |harness| harness.screen().contains(CHECKING));
    assert_eq!(harness.app.settings.refine_key_chars(), 0, "the key left the field for the key file");
    anthropic.release();
    harness.refine_until("the refusal", |harness| {
        harness.flat().contains("could not use that key: anthropic did not accept that api key.")
    });
    assert!(raven_tui::screens::settings::enabled(&harness.app, Item::RefineKey), "the field stays");

    // A good one: checked, then ready; the key went to the key file and never came back to the field.
    anthropic.hold();
    focus(&mut harness, Item::RefineKey);
    harness.type_text("sk-ant-good");
    harness.key(KeyCode::Enter);
    anthropic.wait_for("the second key check", |anthropic| anthropic.waiting() == 1);
    anthropic.release();
    harness.refine_until("the key to be ready", |harness| harness.screen().contains(READY));
    assert!(!raven_tui::screens::settings::enabled(&harness.app, Item::RefineKey), "the field is gone");
    assert!(!harness.screen().contains("sk-ant-…"));
    assert!(harness.screen().contains("remove key"));
    let keys: Vec<Option<String>> = anthropic.checks().into_iter().map(|call| call.api_key).collect();
    assert_eq!(keys, [Some("sk-ant-bad".to_owned()), Some("sk-ant-good".to_owned())]);
    assert!(anthropic.checks().iter().all(|call| call.version.as_deref() == Some("2023-06-01")));

    // The key is in its own owner-only file in this app's data dir — and nowhere on screen or
    // in what the app asked for.
    let file = harness.data.path().join("anthropic-api-key");
    assert_eq!(std::fs::read_to_string(&file).expect("the key file is read"), "sk-ant-good\n");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt as _;
        let mode = std::fs::metadata(&file).expect("metadata").permissions().mode() & 0o777;
        assert_eq!(mode, 0o600);
    }
    assert!(!harness.screen().contains("sk-ant-good"));
    assert!(!format!("{:?}", harness.refine_sent).contains("sk-ant"), "{:?}", harness.refine_sent);
    // … and in no other file: not settings.json, not the database.
    let name = |path: &std::path::PathBuf| path.file_name().map(|name| name.to_string_lossy().into_owned());
    let holding: Vec<_> = files_holding(&harness, "sk-ant-good").iter().filter_map(name).collect();
    assert_eq!(holding, ["anthropic-api-key"]);
    assert!(files_holding(&harness, "sk-ant-bad").is_empty(), "the refused key was replaced");

    // Remembered across launches; "remove key" forgets it.
    let mut harness = harness.relaunch();
    harness.connect_refine(Some(&anthropic), None);
    harness.key(KeyCode::F(2));
    assert!(harness.screen().contains(READY), "{}", harness.screen());
    focus(&mut harness, Item::RemoveKey);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("no api key yet"), "{}", harness.screen());
    assert!(raven_tui::screens::settings::enabled(&harness.app, Item::RefineKey), "the field is back");
    assert!(!file.exists(), "the key file is gone");
    assert!(harness.refine_sent.contains(&RefineRequest::RemoveKey));
}

#[test]
fn a_refine_without_a_key_says_where_to_add_one() {
    let anthropic = FakeAnthropic::start();
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.connect_refine(Some(&anthropic), None);

    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar_text(harness) == NO_KEY);
    assert!(harness.screen().contains(NO_KEY), "{}", harness.screen());
    assert!(bar(&harness).is_some_and(|bar| bar.error));
    assert_eq!(harness.text(), ROUGH);
    assert_eq!(stored(&harness, "Roadmap"), ROUGH);
    assert!(anthropic.calls().is_empty(), "nothing is sent without a key");

    // "close" (Esc) takes the alert away.
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    assert!(!harness.screen().contains(NO_KEY));
}

#[test]
fn a_refine_keeps_running_in_the_background_while_you_work_on_another_note() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    anthropic.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH), ("Groceries", "milk eggs")], &anthropic);

    harness.open("Roadmap");
    assert!(harness.screen().contains("need too ship"));
    harness.alt('r');

    // Loading (the key is checked on the first refine): the bar says so and the whole note
    // shimmers in place.
    harness.refine_until("the key check to start", |harness| bar_text(harness) == CHECKING);
    assert!(harness.screen().contains(CHECKING), "{}", harness.screen());
    let job = harness.app.refine.manager.job(&harness.app.note.as_ref().expect("open").id.clone());
    assert!(matches!(job.map(|job| &job.state), Some(RefineState::Loading { .. })));
    assert_eq!(shimmering(&mut harness).join("\n"), ROUGH);
    // … and it moves: ten steps a second, a frame for each, and no frame when it has not moved.
    let (column, row) = harness.cell_of("met w/");
    let lit: Vec<_> = (0..14)
        .map(|_| {
            harness.settle();
            let before = harness.frames;
            harness.advance(100);
            assert!(harness.app.needs_draw(), "a shimmer step asks for a frame");
            harness.settle();
            assert_eq!(harness.frames, before + 1);
            harness.style_at(column, row).bg
        })
        .collect();
    assert!(lit.windows(2).any(|pair| pair[0] != pair[1]), "the band crosses the text: {lit:?}");
    harness.settle();
    harness.event(raven_tui::Event::Tick);
    assert!(!harness.app.needs_draw(), "a tick inside a step draws nothing");

    // Switch to another note: the refine carries on, its tab shows it.
    harness.open("Groceries");
    assert!(bar(&harness).is_none());
    assert!(!harness.screen().contains(CHECKING));
    assert!(shimmering(&mut harness).is_empty());
    assert!(harness.screen().contains(&format!("{TAB_BUSY}Roadmap")), "{}", harness.screen());
    assert_eq!(harness.app.next_deadline(), None, "nothing shimmers: no timer runs");
    anthropic.release();
    harness.refine_until("the toast", |harness| {
        harness.screen().contains("refined “Roadmap” — it’s in the note")
    });
    assert!(harness.screen().contains(&format!("{TAB_DONE}Roadmap")), "{}", harness.screen());
    assert_eq!(stored(&harness, "Roadmap"), ROUGH);

    // Back on the note: the result is in it (editable), with a small "refined · revert" bar.
    harness.open("Roadmap");
    assert_eq!(bar_text(&harness), strip::REFINED);
    let screen = harness.screen();
    assert!(screen.contains("refined") && screen.contains("revert"), "{screen}");
    assert!(!screen.contains("refining with"), "{screen}");
    assert!(shimmering(&mut harness).is_empty());
    assert_eq!(harness.text(), KEPT);
    harness.advance(800);
    assert_eq!(stored(&harness, "Roadmap"), KEPT);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" now");
    harness.advance(800);
    assert_eq!(stored(&harness, "Roadmap"), format!("{KEPT} now"));

    // Revert: the note is what it was, typed text and all, and the bar is gone.
    harness.alt('u');
    assert!(bar(&harness).is_none());
    assert_eq!(harness.text(), ROUGH);
    harness.advance(800);
    assert_eq!(stored(&harness, "Roadmap"), ROUGH);
}

#[test]
fn one_call_per_refine_the_rules_as_the_system_message_refine_again_then_revert() {
    let blob = "went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place";
    let structured = "## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.";
    let structured_kept = "## market\n- went to the market and bought apples and pears.\n---\n## party\n- called mom about the party on saturday; we decided on the park near her place.\n";
    let anthropic = FakeAnthropic::start();
    anthropic.reply(structured);
    let mut harness = with_key(&[("Saturday", blob)], &anthropic);

    harness.open("Saturday");
    harness.alt('r');
    let pill = bar_text(&harness);
    assert!(
        ["refining with claude haiku 5.5…", CHECKING, "starting claude haiku 5.5…"].contains(&pill.as_str()),
        "{pill}"
    );
    refined(&mut harness);
    let calls = anthropic.completions();
    assert_eq!(calls.len(), 1, "one completion for one refine");
    // `[system, user]`: the rules ride in the Messages API's `system` field, the note in the
    // one user turn.
    assert_eq!(calls[0].system(), REFINE_SYSTEM_PROMPT);
    assert_eq!(calls[0].roles(), ["user"]);
    assert!(calls[0].prompt().ends_with(blob), "{}", calls[0].prompt());
    assert_eq!(calls[0].api_key.as_deref(), Some("sk-ant-scripted"));
    assert_eq!(calls[0].body["model"], "claude-haiku-5-5");
    assert_eq!(calls[0].body["stream"], true);
    assert_eq!(anthropic.checks().len(), 1, "the key is checked once");
    assert_eq!(harness.text(), structured_kept);
    harness.advance(800);
    assert_eq!(stored(&harness, "Saturday"), structured_kept);
    // What it cost, on the bar (the desktop only logs this line).
    let usage = bar(&harness).and_then(|bar| bar.usage).expect("the usage");
    assert_eq!(usage, "claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009");
    assert!(harness.screen().contains("1712 input + 1540 output tokens ≈ $0.0009"), "{}", harness.screen());

    // Refine again, then revert: the note is back to what it was.
    anthropic.reply("## Something else\n\n- other");
    harness.alt('r');
    harness.refine_until("the second refine", |harness| {
        anthropic.completions().len() == 2 && bar_text(harness).starts_with(strip::REFINED)
    });
    assert_eq!(anthropic.checks().len(), 1, "the key is not checked again this session");
    harness.alt('u');
    assert!(bar(&harness).is_none());
    assert_eq!(harness.text(), structured_kept);
    harness.advance(800);
    assert_eq!(stored(&harness, "Saturday"), structured_kept);
}

#[test]
fn highlighted_text_refines_on_its_own_the_rest_of_the_note_is_untouched() {
    let list = "milk eggs bread and also call the dentist tomorrow about the appointment";
    let refined_list = "- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment";
    let anthropic = FakeAnthropic::start();
    anthropic.reply(refined_list);
    anthropic.hold();
    let mut harness = with_key(&[("Errands", &format!("keep this line\n{list}"))], &anthropic);

    harness.open("Errands");
    assert!(harness.screen().contains("milk eggs bread"));
    // Highlight the last line only.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
    assert_eq!(harness.selected().as_deref(), Some(list));
    harness.alt('r');

    // Only the highlighted line shimmers; "keep this line" stays as it is.
    harness.refine_until("the refine to start", |harness| bar_text(harness) == CHECKING);
    assert_eq!(shimmering(&mut harness), [list]);
    anthropic.release();
    refined(&mut harness);
    assert_eq!(harness.text(), format!("keep this line\n{refined_list}"));
    harness.advance(800);
    assert_eq!(stored(&harness, "Errands"), format!("keep this line\n{refined_list}"));
    // Only the highlighted text went to the model.
    let prompt = anthropic.completions()[0].prompt();
    assert!(prompt.contains(list), "{prompt}");
    assert!(!prompt.contains("keep this line"), "{prompt}");

    // The bar's "revert", with the pointer this time.
    let (column, row) = harness.cell_of("revert");
    harness.click(column, row);
    assert!(bar(&harness).is_none());
    assert_eq!(harness.text(), format!("keep this line\n{list}"));
    harness.advance(800);
    assert_eq!(stored(&harness, "Errands"), format!("keep this line\n{list}"));
}

// --- what the desktop's ✦ button and bar do besides, and what a terminal adds --------------------

#[test]
fn refine_on_a_running_refine_cancels_it_and_esc_does_too() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    anthropic.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH)], &anthropic);
    harness.open("Roadmap");

    // ✦ again on a running refine cancels it.
    harness.alt('r');
    harness.refine_until("the refine to start", |harness| bar_text(harness) == CHECKING);
    harness.alt('r');
    assert!(bar(&harness).is_none());
    assert!(harness.refine_sent.iter().any(|request| matches!(request, RefineRequest::Cancel(_))));
    assert!(shimmering(&mut harness).is_empty());

    // The cancelled run ends without touching the note; the next refine is a new run.
    anthropic.release();
    anthropic.wait_for("the cancelled run to pass the key check", |anthropic| anthropic.waiting() == 0);
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(harness.text(), KEPT);
    assert_eq!(anthropic.completions().len(), 1, "the cancelled run never asked for a completion");

    // Esc on the bar of a finished refine closes it; the text stays.
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    assert_eq!(harness.text(), KEPT);

    // Esc while a refine works cancels it, as on the desktop.
    anthropic.reply("## again\n\n- other");
    anthropic.hold();
    harness.alt('r');
    anthropic.wait_for("the completion to be asked for", |anthropic| anthropic.waiting() == 1);
    harness.refine_until("the bar", |harness| bar_text(harness) == "refining with claude haiku 5.5…");
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    anthropic.release();
    assert_eq!(harness.text(), KEPT);
}

#[test]
fn an_empty_note_and_a_few_highlighted_words_are_refused_and_a_note_being_read_goes_live() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    let mut harness = with_key(&[("Empty", "   \n"), ("Roadmap", ROUGH)], &anthropic);

    harness.open("Empty");
    harness.alt('r');
    assert!(harness.screen().contains("write something first"), "{}", harness.screen());
    assert!(harness.app.shell.toasts.iter().any(|toast| toast.text == WRITE_FIRST));
    assert!(bar(&harness).is_none());

    harness.open("Roadmap");
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    for _ in 0..3 {
        harness.chord(KeyCode::Right, KeyModifiers::SHIFT);
    }
    // The highlight grows to its whole line, which is long enough: this one refines.
    assert_eq!(harness.selected().as_deref(), Some("met"));
    harness.alt('r');
    refined(&mut harness);
    assert!(anthropic.completions()[0].prompt().contains("need too ship sync first"));
    assert!(!anthropic.completions()[0].prompt().contains("todo ask jess"));
    harness.alt('u');
    assert_eq!(harness.text(), ROUGH);

    // A line of a few words is too little to work with.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text("\nok then");
    harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
    harness.alt('r');
    assert!(harness.app.shell.toasts.iter().any(|toast| toast.text == HIGHLIGHT_MORE));
    assert!(bar(&harness).is_none());
    assert_eq!(anthropic.completions().len(), 1);

    // A note being read switches to live preview: the result is an edit.
    harness.key(KeyCode::Right);
    assert_eq!(harness.selected(), None);
    harness.ctrl('e');
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Reading);
    anthropic.reply(REFINED);
    harness.alt('r');
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Live);
    harness.refine_until("the second refine", |harness| bar_text(harness).starts_with(strip::REFINED));
    assert_eq!(anthropic.completions().len(), 2);
}

#[test]
fn a_key_from_the_environment_is_used_and_never_stored() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.connect_refine(Some(&anthropic), Some("sk-ant-from-env"));

    harness.key(KeyCode::F(2));
    let screen = harness.flat();
    assert!(screen.contains(READY) && screen.contains(REFINE_KEY_FROM_ENV), "{screen}");
    for item in [Item::RefineKey, Item::SaveKey, Item::RemoveKey] {
        assert!(!raven_tui::screens::settings::enabled(&harness.app, item), "{item:?}");
    }
    assert!(!screen.contains("sk-ant-from-env"));
    harness.key(KeyCode::Esc);

    harness.open("Roadmap");
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(anthropic.completions()[0].api_key.as_deref(), Some("sk-ant-from-env"));
    assert!(!harness.data.path().join("anthropic-api-key").exists(), "the key is not written");
    let files = files_holding(&harness, "sk-ant-from-env");
    assert!(files.is_empty(), "the key is in {files:?}");
}

/// The loopback guard: a run that may only reach loopback — every test, and every binary a
/// test starts — cannot reach `api.anthropic.com`, key or no key.
#[test]
fn under_the_loopback_guard_the_real_anthropic_api_is_out_of_reach() {
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.refine_key_store().save(&Secret::new("sk-ant-scripted")).expect("the key is stored");
    // No fake: the refine thread is left with the real address, as a run without
    // `RAVEN_TEST_ANTHROPIC_URL` is.
    harness.connect_refine(None, None);

    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar(harness).is_some_and(|bar| bar.error));
    let message = bar_text(&harness);
    assert_eq!(
        message,
        "could not reach anthropic: blocked a request to https://api.anthropic.com/v1/messages/count_tokens: \
         this run may only reach loopback"
    );
    assert_eq!(harness.text(), ROUGH);
}

#[test]
fn a_refine_lands_in_the_pane_without_the_keyboard_and_is_saved_at_once() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply(REFINED);
    anthropic.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH), ("Groceries", "milk eggs")], &anthropic);
    harness.open("Groceries");
    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refine to start", |harness| bar_text(harness) == CHECKING);

    // Split right, and work in the other pane: Roadmap keeps shimmering next to it.
    harness.run(vec![]);
    let commands = harness.app.run_command("split.toggle");
    harness.run(commands);
    let split = harness.split_note().expect("a split pane");
    assert_ne!(split, "Roadmap");
    let commands = raven_tui::shell::focus_pane(&mut harness.app, true);
    harness.run(commands);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some(split.as_str()));
    assert!(harness.screen().contains(CHECKING), "the other pane still shows its bar:\n{}", harness.screen());

    anthropic.release();
    harness.refine_until("the refine to land", |harness| {
        harness.app.shell.other.as_ref().is_some_and(|open| open.editor.text() == KEPT)
    });
    // No autosave timer runs for that pane: the text went to the store with the edit.
    assert_eq!(stored(&harness, "Roadmap"), KEPT);
    let screen = harness.screen();
    assert!(screen.contains("refined") && screen.contains("revert"), "{screen}");
}

/// Refine and export as HTML pages, colours included, written to `RAVEN_TUI_EVIDENCE_DIR`, for
/// a person to look at.
#[test]
#[ignore = "evidence: RAVEN_TUI_EVIDENCE_DIR=<dir> cargo test --test flows -- --ignored refine_screens_for_a_person"]
fn refine_screens_for_a_person() {
    let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(std::path::PathBuf::from) else { return };
    std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
    let list = "milk eggs bread and also call the dentist tomorrow about the appointment";
    let anthropic = FakeAnthropic::start();
    anthropic.refuse_key("sk-ant-bad");
    let mut harness =
        Harness::with_notes(130, 34, &[("Roadmap", ROUGH), ("Errands", &format!("keep this line\n{list}"))]);
    harness.connect_refine(Some(&anthropic), None);
    let mut step = 0;
    let mut keep = |harness: &mut Harness, name: &str| {
        step += 1;
        std::fs::write(dir.join(format!("{step:02}-{name}.html")), harness.html())
            .expect("evidence is written");
    };

    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar_text(harness) == NO_KEY);
    keep(&mut harness, "refine-without-a-key");
    harness.key(KeyCode::Esc);

    harness.key(KeyCode::F(2));
    focus(&mut harness, Item::RefineKey);
    harness.type_text("sk-ant-bad");
    keep(&mut harness, "settings-key-typed-as-bullets");
    harness.key(KeyCode::Enter);
    harness.refine_until("the refusal", |harness| harness.flat().contains("did not accept that api key"));
    keep(&mut harness, "settings-key-refused");
    focus(&mut harness, Item::RefineKey);
    harness.type_text("sk-ant-good");
    harness.key(KeyCode::Enter);
    harness.refine_until("the key to be ready", |harness| harness.screen().contains(READY));
    keep(&mut harness, "settings-key-ready");
    harness.key(KeyCode::Esc);

    anthropic.reply(REFINED);
    anthropic.hold();
    harness.open("Roadmap");
    harness.alt('m');
    keep(&mut harness, "note-menu-refine-and-export");
    harness.choose("refine note or selection");
    harness.refine_until("the completion to be asked for", |harness| {
        anthropic.waiting() == 1 && bar_text(harness) == "refining with claude haiku 5.5…"
    });
    harness.advance(600);
    keep(&mut harness, "refining-the-whole-note-shimmers");
    harness.open("Errands");
    keep(&mut harness, "another-note-while-it-runs-tab-mark");
    anthropic.release();
    harness.refine_until("the toast", |harness| harness.screen().contains("it’s in the note"));
    keep(&mut harness, "finished-off-screen-toast");
    harness.open("Roadmap");
    harness.advance(6500);
    keep(&mut harness, "refined-bar-with-usage");
    harness.alt('u');
    keep(&mut harness, "reverted");

    anthropic.reply("- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment");
    anthropic.hold();
    harness.open("Errands");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
    harness.alt('r');
    harness.refine_until("the completion to be asked for", |harness| {
        anthropic.waiting() == 1 && bar_text(harness) == "refining with claude haiku 5.5…"
    });
    harness.advance(700);
    keep(&mut harness, "refining-a-selection-only-its-line-shimmers");
    anthropic.release();
    refined(&mut harness);
    keep(&mut harness, "selection-refined");

    harness.alt('p');
    keep(&mut harness, "export-path-prompt");
    harness.key(KeyCode::Enter);
    keep(&mut harness, "export-saved-as-html-without-a-desktop-app");
    harness.alt('p');
    harness.key(KeyCode::Enter);
    keep(&mut harness, "export-file-exists-enter-replaces");
}
