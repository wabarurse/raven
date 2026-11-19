//! The port held to the TypeScript: `golden/expected/refine.json` is written by
//! `golden/refine.ts`, which runs `shared/notesEngine/src/refine.ts` over the cases of
//! `refine.test.ts` (and the corners where JavaScript and Rust read a pattern differently). The
//! model is scripted on both sides — replies in order, four UTF-16 units at a time.

use std::collections::VecDeque;

use serde_json::{Value, json};

use super::*;

fn golden() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/expected/refine.json"))
        .expect("the golden file parses")
}

fn cases<'a>(golden: &'a Value, section: &str) -> &'a Vec<Value> {
    golden[section].as_array().unwrap_or_else(|| panic!("{section} has cases"))
}

fn text<'a>(case: &'a Value, key: &str) -> &'a str {
    case[key].as_str().unwrap_or("")
}

fn flag(case: &Value, key: &str) -> bool {
    case[key].as_bool().unwrap_or(false)
}

fn number(case: &Value, key: &str, default: usize) -> usize {
    case[key].as_u64().map_or(default, |value| usize::try_from(value).expect("a small number"))
}

/// JSON has one kind of number; `0` and `0.0` are the same progress.
fn plain(value: Value) -> Value {
    match value {
        Value::Number(number) => json!(number.as_f64()),
        Value::Array(items) => items.into_iter().map(plain).collect(),
        Value::Object(fields) => fields.into_iter().map(|(key, value)| (key, plain(value))).collect(),
        other => other,
    }
}

/// Fails with every case that came out different, not only the first.
fn compare(section: &str, failures: Vec<String>, checked: usize) {
    assert!(checked > 0, "{section}: no cases");
    assert!(
        failures.is_empty(),
        "{section}: {} of {checked} differ\n{}",
        failures.len(),
        failures.join("\n")
    );
}

fn check(section: &str, run: impl Fn(&Value) -> Value, expected: impl Fn(&Value) -> Value) {
    let golden = golden();
    let cases = cases(&golden, section);
    let failures = cases
        .iter()
        .filter_map(|case| {
            let (got, want) = (plain(run(case)), plain(expected(case)));
            (got != want).then(|| format!("  case {case}\n   got {got}\n  want {want}"))
        })
        .collect();
    compare(section, failures, cases.len());
}

#[test]
fn the_constants_and_the_system_prompt_are_the_typescripts() {
    let golden = golden();
    assert_eq!(
        golden["constants"],
        json!({
            "REFINE_CHUNK_CHARS": REFINE_CHUNK_CHARS,
            "REFINE_MIN_COVERAGE": REFINE_MIN_COVERAGE,
            "REFINE_MIN_SELECTION": REFINE_MIN_SELECTION,
            "REFINE_SYSTEM_PROMPT": REFINE_SYSTEM_PROMPT,
        })
    );
}

#[test]
fn segments_like_the_typescript() {
    check(
        "segment",
        |case| json!(segment_for_refine(text(case, "text"), number(case, "maxChars", REFINE_CHUNK_CHARS))),
        |case| case["result"].clone(),
    );
}

#[test]
fn cleans_the_models_output_like_the_typescript() {
    check(
        "clean",
        |case| json!(clean_model_output(text(case, "output"), text(case, "title"))),
        |case| case["result"].clone(),
    );
}

#[test]
fn polishes_markdown_like_the_typescript() {
    check(
        "polish",
        |case| json!(polish_markdown(text(case, "markdown"), text(case, "source"), flag(case, "selection"))),
        |case| case["result"].clone(),
    );
}

#[test]
fn knows_structure_and_block_starts_like_the_typescript() {
    check(
        "structure",
        |case| json!([has_structure(text(case, "markdown")), starts_block(text(case, "markdown"))]),
        |case| json!([case["hasStructure"], case["startsBlock"]]),
    );
}

#[test]
fn forces_lowercase_like_the_typescript() {
    check(
        "lowercase",
        |case| {
            let once = force_lowercase(text(case, "markdown"));
            json!([once, force_lowercase(&once)])
        },
        |case| json!([case["result"], case["again"]]),
    );
}

#[test]
fn reports_what_went_missing_like_the_typescript() {
    check(
        "report",
        |case| {
            let report = refine_report(text(case, "original"), text(case, "refined"));
            json!([report, refine_summary(&report), refine_needs_check(&report)])
        },
        |case| json!([case["result"], case["summary"], case["needsCheck"]]),
    );
}

#[test]
fn scores_copies_and_inventions_like_the_typescript() {
    check(
        "copied",
        |case| json!(copied_share(text(case, "original"), text(case, "output"))),
        |case| case["result"].clone(),
    );
    check(
        "invented",
        |case| json!(invented_content(text(case, "original"), text(case, "output"))),
        |case| case["result"].clone(),
    );
}

#[test]
fn writes_the_messages_like_the_typescript() {
    check(
        "messages",
        |case| {
            json!(refine_messages(
                text(case, "text"),
                number(case, "part", 1),
                number(case, "parts", 1),
                flag(case, "selection")
            ))
        },
        |case| case["result"].clone(),
    );
}

/// `refine.test.ts`'s `scriptedModel`: replies in order, four UTF-16 units at a time.
struct Scripted {
    replies: VecDeque<String>,
    calls: Vec<Vec<ChatMessage>>,
    /// Stops a stream after this many pieces: the run was cancelled under it.
    cancel_after: Option<usize>,
}

impl Scripted {
    fn new(case: &Value) -> Self {
        let replies = case["replies"].as_array().expect("replies");
        Self {
            replies: replies.iter().map(|reply| reply.as_str().expect("a reply").to_owned()).collect(),
            calls: Vec::new(),
            cancel_after: None,
        }
    }
}

impl RefineModel for Scripted {
    fn complete(
        &mut self,
        messages: &[ChatMessage],
        on_delta: &mut dyn FnMut(&str),
    ) -> Result<String, String> {
        self.calls.push(messages.to_vec());
        let reply = self.replies.pop_front().unwrap_or_default();
        let units: Vec<u16> = reply.encode_utf16().collect();
        for (at, piece) in units.chunks(4).enumerate() {
            if self.cancel_after.is_some_and(|limit| at >= limit) {
                return Err("cancelled".to_owned());
            }
            on_delta(&String::from_utf16(piece).expect("the cases keep to the basic plane"));
        }
        Ok(reply)
    }
}

#[test]
fn refines_a_note_chunk_by_chunk_like_the_typescript() {
    check(
        "markdown",
        |case| {
            let mut model = Scripted::new(case);
            let mut outputs: Vec<String> = Vec::new();
            let mut on_output = |text: &str| outputs.push(text.to_owned());
            let outcome = refine_markdown(
                &mut model,
                text(case, "source"),
                text(case, "title"),
                flag(case, "selection"),
                Some(&mut on_output),
            );
            // Without a listener nothing is tidied on the way, and the answer is the same.
            let quiet = refine_markdown(
                &mut Scripted::new(case),
                text(case, "source"),
                text(case, "title"),
                flag(case, "selection"),
                None,
            );
            assert_eq!(quiet, outcome);
            json!({ "result": outcome.clone().ok(), "error": outcome.err(), "outputs": outputs, "calls": model.calls })
        },
        |case| json!({ "result": case.get("result"), "error": case.get("error"), "outputs": case["outputs"], "calls": case["calls"] }),
    );
}

/// The manager's state the way the TypeScript's snapshot serialises.
fn snapshot((model, jobs): &(ModelStatus, Vec<RefineJob>)) -> Value {
    let jobs: serde_json::Map<String, Value> =
        jobs.iter().map(|job| (job.note_id.clone(), json!(job))).collect();
    json!({ "model": model, "jobs": jobs })
}

fn range(value: &Value) -> Option<RefineRange> {
    value.as_object().map(|_| RefineRange { from: number(value, "from", 0), to: number(value, "to", 0) })
}

/// What `scriptedModel` and the event loop do between the steps of a scenario: the scripted
/// `load` reports its progress at once, and everything after waits for the next tick.
struct Driver {
    manager: RefineManager,
    model: Scripted,
    fail_load: Option<String>,
    loads: usize,
    /// Runs handed out and not finished: the work, and whether its refine has begun.
    flying: Vec<(RefineWork, bool)>,
}

impl Driver {
    fn begin(&mut self, work: Option<RefineWork>) {
        let Some(work) = work else { return };
        self.loads += 1;
        self.manager.load_progress(work.run, 0.5, "checking your api key…");
        self.flying.push((work, false));
    }

    fn gone(&self, work: &RefineWork) -> bool {
        work.note_id.as_deref().is_none_or(|note| self.manager.job(note).is_none())
    }

    /// One tick of one run: the load settles, or the refine does.
    fn step(&mut self) -> bool {
        let Some((work, loaded)) = self.flying.first().cloned() else { return false };
        if !loaded {
            let result = self.fail_load.clone().map_or(Ok(()), Err);
            let failed = result.is_err();
            self.manager.loaded(work.run, result);
            if failed || work.note_id.is_none() {
                self.flying.remove(0);
            } else if self.gone(&work) {
                // Dismissed while the model loaded: the run stops before it asks for anything.
                self.manager.finished(work.run, Err("cancelled".to_owned()));
                self.flying.remove(0);
            } else {
                self.flying[0].1 = true;
            }
        } else {
            self.model.cancel_after = self.gone(&work).then_some(0);
            let result = refine_markdown(&mut self.model, &work.source, &work.title, work.selection, None);
            self.manager.finished(work.run, result);
            self.flying.remove(0);
        }
        if self.flying.iter().all(|(work, _)| work.note_id.is_none()) {
            let next = self.manager.start_next();
            self.begin(next);
        }
        true
    }
}

#[test]
fn the_manager_goes_through_the_states_of_the_typescript() {
    let golden = golden();
    let scenarios = cases(&golden, "manager");
    let mut failures = Vec::new();
    for scenario in scenarios {
        let mut driver = Driver {
            manager: RefineManager::new("Scripted"),
            model: Scripted::new(scenario),
            fail_load: scenario["failLoad"].as_str().map(str::to_owned),
            loads: 0,
            flying: Vec::new(),
        };
        let mut installed = flag(scenario, "installed");
        for step in scenario["steps"].as_array().expect("steps") {
            let note = text(step, "noteId");
            match text(step, "op") {
                "check" => driver.manager.check_model(Ok(installed)),
                "install" => {
                    let work = driver.manager.install();
                    driver.begin(work);
                }
                "remove" => {
                    driver.manager.remove();
                    installed = false;
                }
                "refine" => {
                    driver.manager.refine(
                        note,
                        text(step, "source"),
                        text(step, "title"),
                        range(&step["range"]),
                    );
                    let work = driver.manager.start_next();
                    driver.begin(work);
                }
                "applied" => {
                    driver.manager.applied(
                        note,
                        text(step, "before"),
                        range(&step["range"]).expect("a range"),
                    );
                }
                "dismiss" => {
                    driver.manager.dismiss(note);
                }
                "until" => {
                    let phase = text(step, "phase");
                    let reached = |driver: &Driver| {
                        driver.manager.job(note).is_some_and(|job| json!(job.state)["phase"] == phase)
                    };
                    while !reached(&driver) && driver.step() {}
                }
                "settle" => while driver.step() {},
                other => panic!("unknown step {other}"),
            }
        }
        let mut history: Vec<Value> = Vec::new();
        for entry in driver.manager.history.iter().map(snapshot) {
            if history.last() != Some(&entry) {
                history.push(entry);
            }
        }
        let history: Vec<Value> = history.into_iter().map(plain).collect();
        let got = plain(
            json!({ "model": driver.manager.name(), "loads": driver.loads, "calls": driver.model.calls.len(), "history": history }),
        );
        let want = plain(
            json!({ "model": scenario["model"], "loads": scenario["loads"], "calls": scenario["calls"], "history": scenario["history"] }),
        );
        if got != want {
            let first = history
                .iter()
                .zip(scenario["history"].as_array().expect("history"))
                .position(|(got, want)| *got != plain(want.clone()))
                .unwrap_or(history.len().min(scenario["history"].as_array().map_or(0, Vec::len)));
            failures.push(format!(
                "  {}: loads {} calls {} snapshots {} (want {} {} {}); first difference at {first}\n   got {}\n  want {}",
                text(scenario, "name"),
                driver.loads,
                driver.model.calls.len(),
                history.len(),
                scenario["loads"],
                scenario["calls"],
                scenario["history"].as_array().map_or(0, Vec::len),
                history.get(first).unwrap_or(&Value::Null),
                plain(scenario["history"].get(first).cloned().unwrap_or(Value::Null)),
            ));
        }
    }
    compare("manager", failures, scenarios.len());
}
