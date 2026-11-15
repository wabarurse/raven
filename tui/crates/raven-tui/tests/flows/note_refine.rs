//! `desktop/e2e/note-refine.spec.ts`: ✦ refine turns a note's rough text into formatted markdown.
//! Since v2 V2 the terminal app refines with OpenAI's `gpt-6-luna` over the owner's key in
//! `~/.raven/settings.toml` (the desktop keeps Claude, D2). The spec scripts a model in the page;
//! here the real refine thread talks to a fake OpenAI API on loopback
//! (`raven_testkit::FakeOpenAi` — no test reaches the real one). Its scenarios, in order: a
//! refine without a key, the in-place shimmer and a refine that keeps running while another
//! note is worked on, the result landing in the note with revert, one call per refine with the
//! rules as the instructions, and a highlighted selection refining on its own.
//!
//! What a terminal adds: the key lives in settings.toml (0600) and a `:settings` save applies a
//! new key or model at once, `OPENAI_API_KEY` supplies it for a run without being stored, a run
//! under the loopback guard cannot reach `api.openai.com`, a long note goes out in chunks, every
//! failure has a sentence (bad key, unknown model, no credit, rate limit, outage, no network,
//! an answer cut short), the bar's keys (Esc, Alt-u), and what the refine cost on the bar.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_core::editor::Mode;
use raven_core::refine::{REFINE_SYSTEM_PROMPT, RefineState};
use raven_testkit::FakeOpenAi;
use raven_tui::refine::{HIGHLIGHT_MORE, TAB_BUSY, TAB_DONE, WRITE_FIRST};
use raven_tui::refine_worker::RefineRequest;
use raven_tui::screens::strip;
use serde_json::json;

use crate::support::Harness;

const ROUGH: &str = "met w/ sam abt the roadmap - need too ship sync first\ntodo ask jess abt settings";
const REFINED: &str = "## Roadmap meeting with Sam\n\n- We need to ship **sync** first.\n\n## To do\n\n- [ ] Ask Jess about settings.\n";
/// What lands in the note: `polishMarkdown` puts a separator between the main sections and drops
/// the blank lines, and a lowercase note stays lowercase.
const KEPT: &str = "## roadmap meeting with sam\n- we need to ship **sync** first.\n---\n## to do\n- [ ] ask jess about settings.\n";
const CHECKING: &str = "checking your api key…";
const NO_KEY: &str = "add openai_api_key to ~/.raven/settings.toml (:settings).";
const WORKING: &str = "refining with gpt-6-luna…";
const KEY: &str = "sk-proj-scripted";

/// A device that already has a key in settings.toml (the spec's `installed: true`).
fn with_key(notes: &[(&str, &str)], openai: &FakeOpenAi) -> Harness {
    let mut harness = Harness::with_notes(120, 40, notes);
    harness.set_openai_key(KEY);
    harness.connect_refine(Some(openai), None);
    harness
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

fn failed(harness: &mut Harness) -> String {
    harness.refine_until("the refine to fail", |harness| bar(harness).is_some_and(|bar| bar.error));
    bar_text(harness)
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

/// The files under the data dir that hold `needle`.
fn files_holding(harness: &Harness, needle: &str) -> Vec<std::path::PathBuf> {
    fn walk(dir: &std::path::Path, needle: &[u8], found: &mut Vec<std::path::PathBuf>) {
        for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.is_dir() {
                walk(&path, needle, found);
            } else if std::fs::read(&path).is_ok_and(|bytes| bytes.windows(needle.len()).any(|w| w == needle))
            {
                found.push(path);
            }
        }
    }
    let mut found = Vec::new();
    walk(harness.data.path(), needle.as_bytes(), &mut found);
    found
}

fn stored(harness: &Harness, title: &str) -> String {
    harness.stored(title).unwrap_or_else(|| panic!("{title:?} is not stored"))
}

#[test]
fn a_refine_without_a_key_says_where_to_add_one() {
    let openai = FakeOpenAi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.connect_refine(Some(&openai), None);

    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar_text(harness) == NO_KEY);
    assert!(harness.screen().contains(NO_KEY), "{}", harness.screen());
    assert!(bar(&harness).is_some_and(|bar| bar.error));
    assert_eq!(harness.text(), ROUGH);
    assert_eq!(stored(&harness, "Roadmap"), ROUGH);
    assert!(openai.calls().is_empty(), "nothing is sent without a key");

    // "close" (Esc) takes the alert away.
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    assert!(!harness.screen().contains(NO_KEY));
}

#[test]
fn a_refine_keeps_running_in_the_background_while_you_work_on_another_note() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    openai.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH), ("Groceries", "milk eggs")], &openai);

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
    openai.release();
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
fn one_call_per_refine_the_body_of_plan_section_5_refine_again_then_revert() {
    let blob = "went to the market and bought apples and pears then called mom about the party on saturday and we decided on the park near her place";
    let structured = "## Market\n\n- Went to the market and bought apples and pears.\n\n## Party\n\n- Called Mom about the party on Saturday; we decided on the park near her place.";
    let structured_kept = "## market\n- went to the market and bought apples and pears.\n---\n## party\n- called mom about the party on saturday; we decided on the park near her place.\n";
    let openai = FakeOpenAi::start();
    openai.reply(structured);
    let mut harness = with_key(&[("Saturday", blob)], &openai);

    harness.open("Saturday");
    harness.alt('r');
    let pill = bar_text(&harness);
    assert!([WORKING, CHECKING, "starting gpt-6-luna…"].contains(&pill.as_str()), "{pill}");
    refined(&mut harness);
    let calls = openai.completions();
    assert_eq!(calls.len(), 1, "one completion for one refine");
    // The request, field for field: `POST /v1/responses`, the key as a bearer only, and the
    // body of plan §5 in this order.
    let call = &calls[0];
    assert_eq!((call.method.as_str(), call.path.as_str()), ("POST", "/v1/responses"));
    assert_eq!(call.authorization.as_deref(), Some("Bearer sk-proj-scripted"));
    let fields: Vec<&str> = call.body.as_object().expect("an object").keys().map(String::as_str).collect();
    assert_eq!(
        fields,
        ["model", "instructions", "input", "reasoning", "max_output_tokens", "store", "stream"]
    );
    assert_eq!(call.body["model"], "gpt-6-luna");
    assert_eq!(call.instructions(), REFINE_SYSTEM_PROMPT);
    assert_eq!(call.roles(), ["user"]);
    assert!(call.prompt().ends_with(blob), "{}", call.prompt());
    assert_eq!(call.body["reasoning"], json!({ "effort": "low" }));
    assert_eq!(call.body["max_output_tokens"], 16_000);
    assert_eq!(call.body["store"], false);
    assert_eq!(call.body["stream"], true);
    assert!(!call.body.to_string().contains(KEY), "the key is never in the body");
    // The key check before it: `GET /v1/models/gpt-6-luna`, once.
    let checks = openai.checks();
    assert_eq!(checks.len(), 1, "the key is checked once");
    assert_eq!((checks[0].path.as_str(), checks[0].api_key()), ("/v1/models/gpt-6-luna", Some(KEY)));
    assert_eq!(harness.text(), structured_kept);
    harness.advance(800);
    assert_eq!(stored(&harness, "Saturday"), structured_kept);
    // What it cost, on the bar.
    let usage = bar(&harness).and_then(|bar| bar.usage).expect("the usage");
    assert_eq!(usage, "gpt-6-luna · 1 712 in · 1 540 out · $0.0009");
    assert!(harness.screen().contains("1 712 in · 1 540 out · $0.0009"), "{}", harness.screen());

    // Refine again (with cached input this time), then revert: the note is back to what it was.
    openai.reply("## Something else\n\n- other");
    openai.set_usage(12_431, 8_000, 2_210);
    harness.alt('r');
    harness.refine_until("the second refine", |harness| {
        openai.completions().len() == 2 && bar_text(harness).starts_with(strip::REFINED)
    });
    assert_eq!(openai.checks().len(), 1, "the key is not checked again this session");
    let usage = bar(&harness).and_then(|bar| bar.usage).expect("the usage");
    assert_eq!(usage, "gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016");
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
    let openai = FakeOpenAi::start();
    openai.reply(refined_list);
    openai.hold();
    let mut harness = with_key(&[("Errands", &format!("keep this line\n{list}"))], &openai);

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
    openai.release();
    refined(&mut harness);
    assert_eq!(harness.text(), format!("keep this line\n{refined_list}"));
    harness.advance(800);
    assert_eq!(stored(&harness, "Errands"), format!("keep this line\n{refined_list}"));
    // Only the highlighted text went to the model.
    let prompt = openai.completions()[0].prompt();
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

/// A note longer than one request takes (30 000 characters a chunk) goes out in pieces, one
/// completion each, in order; the pieces come back together as one edit, and the bar's cost is
/// all of them.
#[test]
fn a_long_note_is_refined_in_chunks_one_completion_each() {
    let words = ["alpha", "bravo", "charlie"];
    let paragraph = |word: &str| format!("{word} wrote this line about the plan").repeat(500);
    let note = words.iter().map(|word| paragraph(word)).collect::<Vec<_>>().join("\n\n");
    // 18 000 characters a paragraph: each fits a 30 000-character chunk, no two do.
    assert_eq!(paragraph("alpha").chars().count(), 18_000);
    let openai = FakeOpenAi::start();
    for word in words {
        openai.reply(&format!("## {word}\n\n{}", paragraph(word)));
    }
    let mut harness = with_key(&[("Long", &note)], &openai);
    harness.open("Long");
    harness.alt('r');
    refined(&mut harness);

    let calls = openai.completions();
    assert_eq!(calls.len(), 3, "one completion per chunk");
    for (call, word) in calls.iter().zip(words) {
        let prompt = call.prompt();
        assert!(prompt.contains(&paragraph(word)), "chunk {word} holds its paragraph");
        for other in words.iter().filter(|other| **other != word) {
            assert!(!prompt.contains(&format!("{other} wrote")), "chunk {word} holds only its own text");
        }
        assert_eq!(call.instructions(), REFINE_SYSTEM_PROMPT);
    }
    let text = harness.text();
    let at = |word: &str| text.find(&format!("## {word}")).unwrap_or_else(|| panic!("## {word} in the note"));
    assert!(at("alpha") < at("bravo") && at("bravo") < at("charlie"), "the pieces are in order");
    let usage = bar(&harness).and_then(|bar| bar.usage).expect("the usage");
    assert_eq!(usage, "gpt-6-luna · 5 136 in · 4 620 out · $0.0028", "three responses");
    // One edit: revert puts the whole note back.
    harness.alt('u');
    assert_eq!(harness.text(), note);
}

/// Every failure has a sentence on the bar, and the note is never touched.
#[test]
fn each_failure_says_what_to_do() {
    const QUOTA: &str = r#"{"error":{"message":"You exceeded your current quota","type":"insufficient_quota","param":null,"code":"insufficient_quota"}}"#;
    const LIMITED: &str = r#"{"error":{"message":"Rate limit reached","type":"requests","param":null,"code":"rate_limit_exceeded"}}"#;
    type Arrange = fn(&FakeOpenAi, &Harness);
    let cases: [(&str, Arrange, &str); 7] = [
        (
            "a key openai does not know (401)",
            |openai, _| openai.refuse_key(KEY),
            "openai did not accept that api key.",
        ),
        (
            "a model the key cannot use (404)",
            |_, harness| harness.set_setting("refine.model", "gpt-7-nova"),
            "this key cannot use gpt-7-nova.",
        ),
        (
            "no credit left (429 insufficient_quota)",
            |openai, _| openai.fail_completions(Some((429, QUOTA))),
            "the openai account is out of credit.",
        ),
        (
            "the rate limit (429)",
            |openai, _| openai.fail_completions(Some((429, LIMITED))),
            "openai's rate limit was hit — try again in a moment.",
        ),
        (
            "an outage (503)",
            |openai, _| openai.fail_completions(Some((503, ""))),
            "openai is having trouble — try again in a moment.",
        ),
        (
            "an answer cut short (response.incomplete)",
            |openai, _| {
                openai.end_streams_with(Some(Some(
                    r#"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#,
                )))
            },
            "the answer was cut short — the note is too long for one rewrite.",
        ),
        (
            "a stream that stops before the end",
            |openai, _| openai.end_streams_with(Some(None)),
            "the connection to openai dropped before the answer was finished.",
        ),
    ];
    for (case, arrange, sentence) in cases {
        let openai = FakeOpenAi::start();
        openai.reply(REFINED);
        let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
        harness.set_openai_key(KEY);
        arrange(&openai, &harness);
        harness.connect_refine(Some(&openai), None);
        harness.open("Roadmap");
        harness.alt('r');
        assert_eq!(failed(&mut harness), sentence, "{case}");
        assert!(harness.screen().contains(sentence), "{case}:\n{}", harness.screen());
        assert_eq!(harness.text(), ROUGH, "{case}: the note is untouched");
        harness.key(KeyCode::Esc);
        assert!(bar(&harness).is_none(), "{case}: Esc closes the bar");
    }

    // No network: nothing listens where OpenAI should be.
    let closed = std::net::TcpListener::bind("127.0.0.1:0").expect("a port");
    let port = closed.local_addr().expect("an address").port();
    drop(closed);
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.set_openai_key(KEY);
    harness.connect_refine_at(&format!("http://127.0.0.1:{port}"), None);
    harness.open("Roadmap");
    harness.alt('r');
    let message = failed(&mut harness);
    assert!(message.starts_with("could not reach openai: "), "{message}");
    assert!(!message.contains(KEY) && !message.contains("127.0.0.1"), "{message}");
    assert_eq!(harness.text(), ROUGH);
}

// --- what the desktop's ✦ button and bar do besides, and what a terminal adds --------------------

#[test]
fn refine_on_a_running_refine_cancels_it_and_esc_does_too() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    openai.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH)], &openai);
    harness.open("Roadmap");

    // ✦ again on a running refine cancels it.
    harness.alt('r');
    harness.refine_until("the refine to start", |harness| bar_text(harness) == CHECKING);
    harness.alt('r');
    assert!(bar(&harness).is_none());
    assert!(harness.refine_sent.iter().any(|request| matches!(request, RefineRequest::Cancel(_))));
    assert!(shimmering(&mut harness).is_empty());

    // The cancelled run ends without touching the note; the next refine is a new run.
    openai.release();
    openai.wait_for("the cancelled run to pass the key check", |openai| openai.waiting() == 0);
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(harness.text(), KEPT);
    assert_eq!(openai.completions().len(), 1, "the cancelled run never asked for a completion");

    // Esc on the bar of a finished refine closes it; the text stays.
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    assert_eq!(harness.text(), KEPT);

    // Esc while a refine works cancels it, as on the desktop.
    openai.reply("## again\n\n- other");
    openai.hold();
    harness.alt('r');
    openai.wait_for("the completion to be asked for", |openai| openai.waiting() == 1);
    harness.refine_until("the bar", |harness| bar_text(harness) == WORKING);
    harness.key(KeyCode::Esc);
    assert!(bar(&harness).is_none());
    openai.release();
    assert_eq!(harness.text(), KEPT);
}

#[test]
fn an_empty_note_and_a_few_highlighted_words_are_refused_and_a_note_being_read_goes_live() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    let mut harness = with_key(&[("Empty", "   \n"), ("Roadmap", ROUGH)], &openai);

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
    assert!(openai.completions()[0].prompt().contains("need too ship sync first"));
    assert!(!openai.completions()[0].prompt().contains("todo ask jess"));
    harness.alt('u');
    assert_eq!(harness.text(), ROUGH);

    // A line of a few words is too little to work with.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text("\nok then");
    harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
    harness.alt('r');
    assert!(harness.app.shell.toasts.iter().any(|toast| toast.text == HIGHLIGHT_MORE));
    assert!(bar(&harness).is_none());
    assert_eq!(openai.completions().len(), 1);

    // A note being read switches to live preview: the result is an edit.
    harness.key(KeyCode::Right);
    assert_eq!(harness.selected(), None);
    harness.ctrl('e');
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Reading);
    openai.reply(REFINED);
    harness.alt('r');
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Live);
    harness.refine_until("the second refine", |harness| bar_text(harness).starts_with(strip::REFINED));
    assert_eq!(openai.completions().len(), 2);
}

#[test]
fn a_key_from_the_environment_is_used_never_stored_and_a_save_does_not_override_it() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.set_openai_key("sk-proj-in-the-file");
    harness.connect_refine(Some(&openai), Some("sk-proj-from-env"));
    assert!(harness.app.refine.key_from_env);

    harness.open("Roadmap");
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(openai.completions()[0].api_key(), Some("sk-proj-from-env"));
    let files = files_holding(&harness, "sk-proj-from-env");
    assert!(files.is_empty(), "the key is in {files:?}");

    harness.alt('u');
    assert_eq!(harness.text(), ROUGH);

    // A save of settings.toml with another key leaves the environment's in charge.
    harness.editor = Some(Box::new(|path: &std::path::Path| {
        raven_store::settings::set(path, "openai_api_key", "sk-proj-saved-later").expect("set");
    }));
    harness.run_command("settings.edit");
    assert!(
        !harness.refine_sent.iter().any(|request| matches!(request, RefineRequest::Configure(_))),
        "nothing to tell the refine thread"
    );
    openai.reply(REFINED);
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(openai.completions()[1].api_key(), Some("sk-proj-from-env"));
}

/// The key, the model and the effort are read again when settings.toml is saved (`:settings`;
/// F2 until V3's command row): a refine that said "add openai_api_key" works after the key is
/// saved, without a restart; a new model is checked again and named on the bar.
#[test]
fn a_key_or_model_saved_in_settings_toml_is_used_without_a_restart() {
    let openai = FakeOpenAi::start();
    openai.add_model("gpt-6-sol");
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.connect_refine(Some(&openai), None);
    harness.open("Roadmap");
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar_text(harness) == NO_KEY);
    harness.key(KeyCode::Esc);

    harness.editor = Some(Box::new(|path: &std::path::Path| {
        raven_store::settings::set(path, "openai_api_key", KEY).expect("set");
    }));
    harness.run_command("settings.edit");
    assert!(harness.refine_sent.iter().any(|request| matches!(request, RefineRequest::Configure(_))));
    openai.reply(REFINED);
    harness.alt('r');
    refined(&mut harness);
    assert_eq!(harness.text(), KEPT);
    assert_eq!(openai.completions()[0].api_key(), Some(KEY));
    assert_eq!(openai.completions()[0].body["model"], "gpt-6-luna");
    harness.alt('u');

    // Another model and effort: checked again, sent, and on the bar; no price is known for it.
    harness.editor = Some(Box::new(|path: &std::path::Path| {
        raven_store::settings::set(path, "refine.model", "gpt-6-sol").expect("set");
        raven_store::settings::set(path, "refine.effort", "medium").expect("set");
    }));
    harness.run_command("settings.edit");
    assert_eq!(harness.app.refine.manager.name(), "gpt-6-sol");
    openai.reply(REFINED);
    openai.hold();
    harness.alt('r');
    // The new model is checked first: the key may not reach it.
    openai.wait_for("the key check", |openai| openai.waiting() == 1 && openai.checks().len() == 2);
    harness.refine_until("the bar", |harness| bar_text(harness) == CHECKING);
    openai.release();
    refined(&mut harness);
    let checks = openai.checks();
    assert_eq!(
        checks.iter().map(|call| call.path.as_str()).collect::<Vec<_>>(),
        ["/v1/models/gpt-6-luna", "/v1/models/gpt-6-sol"]
    );
    let body = &openai.completions()[1].body;
    assert_eq!(
        (body["model"].as_str(), body["reasoning"]["effort"].as_str()),
        (Some("gpt-6-sol"), Some("medium"))
    );
    let usage = bar(&harness).and_then(|bar| bar.usage).expect("the usage");
    assert_eq!(usage, "gpt-6-sol · 1 712 in · 1 540 out");
    harness.alt('u');

    // The key taken out again: back to "add openai_api_key", and nothing is sent.
    harness.editor = Some(Box::new(|path: &std::path::Path| {
        raven_store::settings::set(path, "openai_api_key", "").expect("set");
    }));
    harness.run_command("settings.edit");
    let sent = openai.calls().len();
    harness.alt('r');
    harness.refine_until("the refusal", |harness| bar_text(harness) == NO_KEY);
    assert_eq!(openai.calls().len(), sent);
}

/// The loopback guard: a run that may only reach loopback — every test, and every binary a
/// test starts — cannot reach `api.openai.com`, key or no key.
#[test]
fn under_the_loopback_guard_the_real_openai_api_is_out_of_reach() {
    let mut harness = Harness::with_notes(120, 40, &[("Roadmap", ROUGH)]);
    harness.set_openai_key(KEY);
    // No fake: the refine thread is left with the real address, as a run without
    // `RAVEN_TEST_OPENAI_URL` is.
    harness.connect_refine(None, None);

    harness.open("Roadmap");
    harness.alt('r');
    let message = failed(&mut harness);
    assert_eq!(
        message,
        "could not reach openai: blocked a request to https://api.openai.com/v1/models/gpt-6-luna: \
         this run may only reach loopback"
    );
    assert_eq!(harness.text(), ROUGH);
}

#[test]
fn a_refine_lands_in_the_pane_without_the_keyboard_and_is_saved_at_once() {
    let openai = FakeOpenAi::start();
    openai.reply(REFINED);
    openai.hold();
    let mut harness = with_key(&[("Roadmap", ROUGH), ("Groceries", "milk eggs")], &openai);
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

    openai.release();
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
    let openai = FakeOpenAi::start();
    let mut harness =
        Harness::with_notes(130, 34, &[("Roadmap", ROUGH), ("Errands", &format!("keep this line\n{list}"))]);
    harness.connect_refine(Some(&openai), None);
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

    let mut harness = harness.relaunch();
    harness.set_openai_key(KEY);
    harness.connect_refine(Some(&openai), None);

    openai.reply(REFINED);
    openai.hold();
    harness.open("Roadmap");
    harness.alt('m');
    keep(&mut harness, "note-menu-refine-and-export");
    harness.choose("refine note or selection");
    harness.refine_until("the completion to be asked for", |harness| {
        openai.waiting() == 1 && bar_text(harness) == WORKING
    });
    harness.advance(600);
    keep(&mut harness, "refining-the-whole-note-shimmers");
    harness.open("Errands");
    keep(&mut harness, "another-note-while-it-runs-tab-mark");
    openai.release();
    harness.refine_until("the toast", |harness| harness.screen().contains("it’s in the note"));
    keep(&mut harness, "finished-off-screen-toast");
    harness.open("Roadmap");
    harness.advance(6500);
    keep(&mut harness, "refined-bar-with-usage");
    harness.alt('u');
    keep(&mut harness, "reverted");

    openai.reply("- milk\n- eggs\n- bread\n- [ ] call the dentist tomorrow about the appointment");
    openai.hold();
    harness.open("Errands");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.chord(KeyCode::Home, KeyModifiers::SHIFT);
    harness.alt('r');
    harness.refine_until("the completion to be asked for", |harness| {
        openai.waiting() == 1 && bar_text(harness) == WORKING
    });
    harness.advance(700);
    keep(&mut harness, "refining-a-selection-only-its-line-shimmers");
    openai.release();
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
