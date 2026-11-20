//! The port held to `shared/notesEngine/src/knowledge.ts`: every expectation here was written
//! by the TypeScript (`tui/golden/knowledge.ts`), from hand-written cases and from thousands of
//! generated ones. Positions are converted to JavaScript's units before they are compared.

use std::sync::Arc;

use serde_json::{Value, json};

use super::chars::byte_of_unit;
use super::parse::js_prose_mask;
use super::*;
use crate::Note;
use crate::assert_json;

fn golden() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/expected/knowledge.json")).expect("golden parses")
}

fn cases() -> Value {
    serde_json::from_str(include_str!("../../../../../../tui/golden/cases/knowledge.json")).expect("cases parse")
}

fn text<'a>(value: &'a Value, key: &str) -> &'a str {
    value[key].as_str().unwrap_or_else(|| panic!("{key} is a string in {value}"))
}

fn list<'a>(value: &'a Value, key: &str) -> &'a [Value] {
    value[key].as_array().unwrap_or_else(|| panic!("{key} is a list"))
}

fn note(value: &Value) -> Note {
    Note {
        id: text(value, "id").to_owned(),
        title: text(value, "title").to_owned(),
        content: text(value, "content").to_owned(),
        is_bookmarked: false,
        is_public: false,
        created_at: String::new(),
        updated_at: String::new(),
    }
}

fn reference_json(content: &str, reference: &Reference) -> Value {
    let mut dumped = json!({
        "from": unit_of_byte(content, reference.from),
        "to": unit_of_byte(content, reference.to),
        "target": reference.target,
        "embed": reference.embed,
    });
    if let Some(alias) = &reference.alias {
        dumped["alias"] = json!(alias);
    }
    dumped
}

fn metadata_json(content: &str, metadata: &NoteMetadata) -> Value {
    let unit = |byte: usize| unit_of_byte(content, byte);
    json!({
        "headings": metadata.headings.iter().map(|heading| json!({
            "title": heading.title, "level": heading.level, "from": unit(heading.from), "to": unit(heading.to),
        })).collect::<Vec<_>>(),
        "blocks": metadata.blocks.iter().map(|block| json!({
            "id": block.id, "from": unit(block.from), "to": unit(block.to),
        })).collect::<Vec<_>>(),
        "tags": metadata.tags,
        "aliases": metadata.aliases,
        "references": metadata.references.iter().map(|reference| reference_json(content, reference)).collect::<Vec<_>>(),
    })
}

fn references_json(index: &NoteIndex) -> Value {
    let dumped: Vec<Value> = index
        .references()
        .map(|found| {
            let mut dumped = reference_json(&found.source.content, found.reference);
            dumped["sourceId"] = json!(found.source.id);
            dumped["targetId"] = json!(found.target.map(|note| &note.id));
            dumped["destination"] = json!(
                found.destination.map(|at| found.target.map_or(at, |note| unit_of_byte(&note.content, at)))
            );
            dumped["ambiguous"] = json!(found.ambiguous);
            dumped
        })
        .collect();
    json!(dumped)
}

fn check_parse(group: &str, minimum: usize) {
    let golden = golden();
    let cases = list(&golden, group);
    assert!(cases.len() >= minimum, "{group}: {} cases", cases.len());
    for case in cases {
        let content = text(case, "content");
        assert_eq!(js_prose_mask(content), text(case, "mask"), "mask of {content:?}");
        let mask = prose_mask(content);
        assert_eq!(mask.len(), content.len(), "the mask keeps every byte's place: {content:?}");
        assert_json!(metadata_json(content, &parse_note(content)), case["metadata"], "parse of {content:?}");
    }
}

#[test]
fn parse_and_mask_match_the_typescript() {
    check_parse("parse", 100);
}

#[test]
fn generated_notes_parse_like_the_typescript() {
    check_parse("generatedParse", 1500);
}

#[test]
fn strip_markdown_matches_the_typescript() {
    let golden = golden();
    let cases = list(&golden, "strip");
    assert!(cases.len() >= 700);
    for case in cases {
        let markdown = text(case, "markdown");
        assert_eq!(strip_markdown(markdown), text(case, "text"), "{markdown:?}");
    }
}

#[test]
fn excerpts_match_the_typescript() {
    let golden = golden();
    let cases = list(&golden, "excerpt");
    assert!(cases.len() >= 800);
    for case in cases {
        let content = text(case, "content");
        let offset = case["offset"].as_u64().expect("offset") as usize;
        let length = case["length"].as_u64().map_or(EXCERPT_LENGTH, |length| length as usize);
        assert_eq!(
            note_excerpt(content, offset, length),
            text(case, "excerpt"),
            "{content:?} at {offset}, {length} long"
        );
    }
}

#[test]
fn titles_order_like_locale_compare() {
    let (golden, cases) = (golden(), cases());
    let expected = list(&golden, "compare");
    let inputs = list(&cases, "compare");
    assert_eq!(expected.len(), inputs.len());
    for (titles, expected) in inputs.iter().zip(expected) {
        let mut titles: Vec<&str> =
            titles.as_array().expect("titles").iter().filter_map(Value::as_str).collect();
        let mut by_key = titles.clone();
        titles.sort_by(|a, b| compare_titles(a, b));
        assert_eq!(json!(titles), *expected);
        by_key.sort_by_key(|title| title_sort_key(title));
        assert_eq!(json!(by_key), *expected, "sort keys order like the comparison");
    }
}

fn check_vault(vault: &Value, index: &NoteIndex, built: &str) {
    let name = format!("{} ({built})", text(vault, "name"));
    let notes: Vec<Note> = list(vault, "notes").iter().map(note).collect();
    assert_eq!(index.len(), notes.len(), "{name}");

    let expected = vault["metadata"].as_object().expect("metadata");
    for (id, expected) in expected {
        // `Map` keeps the last note of an id; so does the index.
        let note = index.get(id).unwrap_or_else(|| panic!("{name}: {id} is indexed"));
        let metadata = index.metadata(id).expect("metadata");
        assert_json!(metadata_json(&note.content, metadata), *expected, "{name}: metadata of {id}");
    }
    assert_json!(references_json(index), vault["references"], "{name}: references");

    let mut counted = std::collections::HashMap::new();
    for reference in list(vault, "references") {
        if let Some(id) = reference["targetId"].as_str() {
            *counted.entry(id).or_insert(0) += 1;
        }
    }
    for note in &notes {
        let expected = counted.get(note.id.as_str()).copied().unwrap_or(0);
        assert_eq!(index.backlinks(&note.id), expected, "{name}: backlinks of {}", note.id);
    }

    for case in list(vault, "resolve") {
        let (source, target) = (text(case, "sourceId"), text(case, "target"));
        let found = index.resolve_target(source, target);
        let dumped = json!({
            "sourceId": source,
            "target": target,
            "noteId": found.note.map(|note| &note.id),
            "destination": found.destination.map(|at| found.note.map_or(at, |note| unit_of_byte(&note.content, at))),
            "ambiguous": found.ambiguous,
            "section": found.section,
        });
        assert_json!(dumped, *case, "{name}: resolve {target:?} from {source}");
    }

    for case in list(vault, "embed") {
        let (source, target) = (text(case, "sourceId"), text(case, "target"));
        let found = embedded_content(index, source, target);
        let dumped = json!({
            "sourceId": source, "target": target, "noteId": found.note.map(|note| &note.id), "content": found.content,
        });
        assert_json!(dumped, *case, "{name}: embed {target:?} from {source}");
    }

    for case in list(vault, "rename") {
        let (target, title) = (text(case, "targetId"), text(case, "title"));
        let updates: Vec<Value> = rename_references(index, target, title)
            .into_iter()
            .map(|update| json!({ "id": update.id, "content": update.content }))
            .collect();
        assert_json!(json!(updates), case["updates"], "{name}: rename {target} to {title:?}");
    }

    for case in list(vault, "search") {
        let query = text(case, "query");
        let hits = search_notes(index, query);
        let results: Vec<Value> = hits
            .iter()
            .map(|hit| {
                let note = index.note(hit.position);
                assert_eq!(
                    hit.offset,
                    byte_of_unit(&note.content, hit.unit_offset()).0,
                    "{name}: {query:?} offset in bytes"
                );
                json!({ "id": note.id, "offset": hit.unit_offset(), "excerpt": hit.excerpt(index), "score": hit.score })
            })
            .collect();
        assert_json!(json!(results), case["results"], "{name}: search {query:?}");
    }

    for case in list(vault, "quickSwitch") {
        let query = text(case, "query");
        let ids: Vec<&str> =
            quick_switch_notes(index, query).into_iter().map(|at| index.note(at).id.as_str()).collect();
        assert_json!(json!(ids), case["ids"], "{name}: quick switch {query:?}");
    }

    let files: Vec<NoteFile<'_>> = list(vault, "files")
        .iter()
        .map(|file| NoteFile { id: text(file, "id"), url: text(file, "url") })
        .collect();
    let attachments: Vec<Value> = note_attachment_references(index.notes(), &files)
        .into_iter()
        .map(|found| json!({ "sourceId": found.source_id, "target": found.target }))
        .collect();
    assert_json!(json!(attachments), vault["attachments"], "{name}: attachments");
}

fn notes_of(vault: &Value) -> Arc<Vec<Note>> {
    Arc::new(list(vault, "notes").iter().map(note).collect())
}

#[test]
fn vaults_match_the_typescript() {
    let golden = golden();
    let vaults = list(&golden, "vaults");
    assert!(vaults.len() >= 60);
    for vault in vaults {
        check_vault(vault, &NoteIndex::build(notes_of(vault)), "built");
    }
}

/// One indexer taken through every vault in turn — the ids repeat from vault to vault, so each
/// step is a batch of edits, renames, additions and removals — must answer after each step
/// exactly as an index built from nothing does, which is to say as the TypeScript does.
#[test]
fn an_updated_index_is_the_built_one() {
    let golden = golden();
    let vaults = list(&golden, "vaults");
    let mut indexer = Indexer::new();
    for round in ["forward", "back"] {
        let ordered: Vec<&Value> =
            if round == "forward" { vaults.iter().collect() } else { vaults.iter().rev().collect() };
        for vault in ordered {
            indexer.update(notes_of(vault));
            check_vault(vault, indexer.index(), round);
        }
    }
}

/// One note at a time: every vault reached by single-note steps from the one before.
#[test]
fn single_note_updates_keep_the_index_right() {
    let golden = golden();
    let vaults = list(&golden, "vaults");
    let mut indexer = Indexer::new();
    let mut current: Vec<Note> = Vec::new();
    for vault in vaults {
        let wanted = notes_of(vault);
        // Shrink or grow to size, then replace note by note.
        while current.len() > wanted.len() {
            current.pop();
            indexer.update(Arc::new(current.clone()));
        }
        for (at, note) in wanted.iter().enumerate() {
            if at < current.len() {
                current[at] = note.clone();
            } else {
                current.push(note.clone());
            }
            let changes = indexer.update(Arc::new(current.clone()));
            assert!(changes.parsed <= 1, "one note changed, {} parsed", changes.parsed);
        }
        check_vault(vault, indexer.index(), "note by note");
    }
}
