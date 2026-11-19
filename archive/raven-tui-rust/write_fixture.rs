use std::path::PathBuf;

use raven_core::editor::Editor;
use raven_store::{BlobDir, DataDir, NoteWrite, State, Store};
use serde_json::json;

fn main() {
    let base = PathBuf::from(std::env::args().nth(1).expect("a target dir"));
    let data = DataDir::at(base.clone(), false);
    data.create().expect("creates");
    let mut store = Store::open(&data.db_path()).expect("opens");
    store.set_clock(|| 1_763_400_000_000);
    let blobs = BlobDir::new(data.blobs_dir());

    let groceries = store
        .create_note(&NoteWrite {
            title: Some("Groceries".into()),
            content: Some("- [ ] oat milk\n- [x] coffee ☕\n- [ ] 中文 and 𝄞 and café\n".into()),
            ..NoteWrite::default()
        })
        .expect("note");
    store
        .update_note(&groceries.id, &NoteWrite { is_bookmarked: Some(true), ..NoteWrite::default() })
        .expect("bookmark");
    let trip = store
        .create_note(&NoteWrite {
            title: Some("trip to lisbon".into()),
            content: Some(
                "# Plan\n\nbuy things from [[Groceries]] and see [[Groceries#coffee|the coffee]].\n\n| day | what |\n| --- | --- |\n| mon | tram 28 |\n| tue | belém |\n\n```rust\nfn main() {}\n```\n"
                    .into(),
            ),
            ..NoteWrite::default()
        })
        .expect("note");
    let untitled = store.create_note(&NoteWrite::content("no title here\n\njust text")).expect("note");
    let trashed = store
        .create_note(&NoteWrite { title: Some("old draft".into()), content: Some("gone".into()), ..NoteWrite::default() })
        .expect("note");
    store.delete_note(&trashed.id).expect("trash");
    store
        .update_note(&trip.id, &NoteWrite { is_public: Some(true), ..NoteWrite::default() })
        .expect("public");

    let png: Vec<u8> = vec![
        0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d, 0x49, 0x48, 0x44, 0x52, 0, 0, 0, 1, 0, 0, 0,
        1, 8, 6, 0, 0, 0, 0x1f, 0x15, 0xc4, 0x89, 0, 0, 0, 0x0d, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8,
        0xcf, 0xc0, 0xf0, 0x1f, 0, 0x05, 0, 0x01, 0xff, 0x89, 0x99, 0x3d, 0x1d, 0, 0, 0, 0, 0x49, 0x45, 0x4e, 0x44,
        0xae, 0x42, 0x60, 0x82,
    ];
    let image = store.create_file_from_bytes(&blobs, "dot.png", "image/png", &png).expect("file");
    let pdf = store
        .create_file_from_bytes(&blobs, "Scan.PDF", "application/pdf", b"%PDF-1.4\n%fixture\n")
        .expect("file");
    store.rename_file(&pdf, "scanned receipt").expect("rename");
    store
        .update_note(
            &untitled.id,
            &NoteWrite::content(format!("no title here\n\n![[dot.png]]\n\n![[{pdf}]]\n")),
        )
        .expect("embed");
    store.set_sync_state("revision_cursor", "17").expect("cursor");
    store.set_sync_state("sync_server", "http://127.0.0.1:47011").expect("server");

    let settings = data.settings_path();
    for (key, value) in [
        ("server_url", "http://127.0.0.1:47011"),
        ("api_token", "tok-rust-fixture-0123"),
        ("openai_api_key", "sk-rust-fixture-0123"),
        ("icons", "ascii"),
        ("display.images", "blocks"),
        ("graph.orphans", "false"),
    ] {
        raven_store::settings::set(&settings, key, value).expect("setting");
    }

    let mut state = State::load(&data.state_path()).expect("state");
    state.set("twozero.notes.sort", json!("title"));
    state.set("twozero.notes.modes", json!({ trip.id.clone(): "source" }));
    state.set("twozero.notes.positions", json!({ trip.id.clone(): { "anchor": 12, "head": 12, "scrollTop": 0 } }));
    state.set("twozero.tui.listFolds", json!(["yesterday", "month:2025-11"]));
    state.set("twozero.tui.graphics", json!({ "ghostty": { "graphics": "kitty" } }));
    state.set(
        "twozero.saved-graphs",
        json!([{ "id": "g1", "name": "lisbon", "settings": { "tags": true, "attachments": false, "orphans": false } }]),
    );
    state.save().expect("saves state");

    let original = store.get_note(&trip.id).expect("reads").expect("exists").content;
    let mut editor = Editor::new(&original);
    editor.replace_range(0, 0, "Tuesday: ", 1_763_400_001_000);
    editor.replace_range(0, 0, "x", 1_763_400_009_000);
    let bytes = editor.history_file().expect("history");
    store.update_note(&trip.id, &NoteWrite::content(editor.text())).expect("saves the edit");
    raven_store::undo::save(&data.undo_dir(), &trip.id, &bytes).expect("undo");

    let lock = raven_store::locks::try_lock(&raven_store::locks::note_lock_path(&data.locks_dir(), &groceries.id))
        .expect("locks")
        .expect("free");
    drop(lock);
    std::fs::write(
        data.sync_status_path(),
        "{\"status\":\"idle\",\"error\":null,\"syncedAt\":1763400000000,\"pid\":4242}\n",
    )
    .expect("status");
    store.connection().execute_batch("PRAGMA wal_checkpoint(TRUNCATE)").expect("checkpoint");
    drop(store);

    let ids = json!({
        "groceries": groceries.id,
        "trip": trip.id,
        "untitled": untitled.id,
        "trashed": trashed.id,
        "image": image,
        "pdf": pdf,
        "tripBeforeEdit": original,
    });
    println!("{ids}");
}
