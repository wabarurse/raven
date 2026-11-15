//! `~/.raven/settings.toml` (v2 plan §4, V1): the server and the api token live there, sync
//! uses them, and saving the file again (`:settings`; F2 until V3's command row) restarts sync
//! with what changed — no settings screen. It also carries `desktop/e2e/api-token.spec.ts`: the
//! shared token rides on every request as `Authorization: Bearer …`, a device without one keeps
//! working against an open server, and a 401 reads as "api token rejected", recovering without
//! a restart once the right token is saved. The spec's three handwritten-preview cases are at
//! the end (phase 9).
//!
//! What a terminal adds: the file is the owner's alone (0600, tightened if widened), the token is
//! never drawn, `RAVEN_API_TOKEN` / `RAVEN_API_URL` supply values for a run without being
//! written, and a file that does not parse keeps the last good values and says where it broke.

use raven_testkit::FakeApi;
use raven_testkit::fake_api::Call;

use crate::support::{Env, Harness};

const TOKEN: &str = "flows-terminal-token";

fn api_calls(api: &FakeApi) -> Vec<Call> {
    api.api_calls()
}

fn pulled(api: &FakeApi) -> bool {
    api_calls(api).iter().any(|call| call.path() == "/api/sync/pull")
}

fn bearer() -> Option<String> {
    Some(format!("Bearer {TOKEN}"))
}

/// The editor of `:settings`, scripted: it sets `key` to `value` and saves.
fn editor_sets(harness: &mut Harness, key: &'static str, value: String) {
    harness.editor = Some(Box::new(move |path: &std::path::Path| {
        raven_store::settings::set(path, key, &value).expect("the editor saves");
    }));
}

#[test]
fn a_token_in_settings_toml_is_sent_with_every_api_request() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.set_setting("api_token", TOKEN);
    harness.connect(&Env::server(&api));
    assert!(pulled(&api), "the startup pull went out");
    assert_eq!(harness.pill(), "synced · just now");
    let calls = api_calls(&api);
    assert!(!calls.is_empty());
    for call in &calls {
        assert_eq!(call.authorization, bearer(), "{} {}", call.method, call.url);
    }
    assert!(!harness.screen().contains(TOKEN), "the token is never drawn");
    assert_eq!(harness.blocked(), [] as [&str; 0]);
}

#[test]
fn without_a_token_nothing_is_sent_and_an_open_server_syncs_as_before() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    assert!(pulled(&api));
    assert!(api_calls(&api).iter().all(|call| call.authorization.is_none()));
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    // The first launch made the file, from the template, owner-only.
    let text = std::fs::read_to_string(harness.settings_path()).expect("settings.toml exists");
    assert_eq!(text, raven_store::settings::TEMPLATE);
    assert_eq!(raven_store::fsx::mode(&harness.settings_path()), Some(0o600));
}

#[test]
fn a_401_reads_as_api_token_rejected_and_saving_the_right_token_recovers_the_sync() {
    // The real server's answer when RAVEN_API_TOKEN is set and ours is missing or wrong.
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    assert_eq!(harness.pill(), "api token rejected · check settings");

    // F2 (`:settings`): the editor writes the token, the app reads the file again.
    editor_sets(&mut harness, "api_token", TOKEN.to_owned());
    harness.ex("settings");
    assert_eq!(harness.edits, 1);
    assert_eq!(harness.stored_token().expose(), TOKEN);
    // Saving it is enough: the run that follows carries it.
    assert_eq!(harness.pill(), "synced · just now");
    assert!(!harness.screen().contains(TOKEN));

    let before = api_calls(&api).len();
    harness.ex("sync");
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    let after = api_calls(&api)[before..].to_vec();
    assert!(!after.is_empty(), "sync now sent a request");
    assert!(after.iter().all(|call| call.authorization == bearer()), "{after:?}");

    // The token is per device: it survives a restart and the first pull already carries it.
    let before = api_calls(&api).len();
    let mut harness = harness.relaunch();
    harness.connect(&Env::server(&api));
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    let after = api_calls(&api)[before..].to_vec();
    assert!(!after.is_empty() && after.iter().all(|call| call.authorization == bearer()), "{after:?}");
}

#[test]
fn a_new_server_in_settings_toml_moves_sync_there_without_a_restart() {
    let first = FakeApi::start();
    let second = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.set_setting("server_url", &first.url());
    harness.connect(&Env::default());
    assert!(pulled(&first));
    assert_eq!(harness.app.sync.server, first.url());

    editor_sets(&mut harness, "server_url", second.url());
    harness.ex("settings");
    assert_eq!(harness.app.sync.server, second.url());
    assert!(pulled(&second), "the run after the save went to the new server");
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    assert_eq!(harness.blocked(), [] as [&str; 0]);
}

#[test]
fn the_environment_wins_is_never_written_and_a_save_does_not_override_it() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let elsewhere = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    // A different token and server in the file; the environment's are the ones used.
    harness.set_setting("api_token", "stored-and-wrong");
    harness.set_setting("server_url", &elsewhere.url());
    let env = Env { api_token: Some(TOKEN.to_owned()), ..Env::server(&api) };
    harness.connect(&env);
    assert_eq!(harness.pill(), "synced · just now");
    assert!(api_calls(&api).iter().all(|call| call.authorization == bearer()));
    assert!(elsewhere.calls().is_empty(), "RAVEN_API_URL wins over server_url");

    // Saving the file changes neither for this run.
    editor_sets(&mut harness, "api_token", "also-wrong".to_owned());
    harness.ex("settings");
    harness.ex("sync");
    assert!(api_calls(&api).iter().all(|call| call.authorization == bearer()));
    let text = std::fs::read_to_string(harness.settings_path()).expect("settings.toml");
    assert!(!text.contains(TOKEN), "the environment's token was written");
    assert!(text.contains("also-wrong"));
}

#[test]
fn a_broken_save_keeps_the_last_good_values_and_says_where() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.set_setting("api_token", TOKEN);
    harness.connect(&Env::server(&api));
    assert_eq!(harness.pill(), "synced · just now");

    harness.editor = Some(Box::new(|path: &std::path::Path| {
        let text = std::fs::read_to_string(path).expect("reads");
        std::fs::write(path, text.replace("server_url = \"\"", "server_url = 7")).expect("writes");
    }));
    harness.ex("settings");
    let screen = harness.flat();
    assert!(screen.contains("settings.toml:2: server_url: expected a string"), "{}", harness.screen());
    // The token in force is still the good one.
    let before = api_calls(&api).len();
    harness.ex("sync");
    assert!(api_calls(&api)[before..].iter().all(|call| call.authorization == bearer()));
    assert_eq!(harness.pill(), "synced · just now");

    // Fixed: the message goes.
    harness.editor = Some(Box::new(|path: &std::path::Path| {
        let text = std::fs::read_to_string(path).expect("reads");
        std::fs::write(path, text.replace("server_url = 7", "server_url = \"\"")).expect("writes");
    }));
    harness.ex("settings");
    assert!(!harness.flat().contains("settings.toml:2"), "{}", harness.screen());
}

#[cfg(unix)]
#[test]
fn a_settings_file_readable_by_others_is_tightened_and_the_owner_is_told() {
    use std::os::unix::fs::PermissionsExt as _;
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    harness.editor = Some(Box::new(|path: &std::path::Path| {
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o644)).expect("chmod");
    }));
    harness.ex("settings");
    assert!(harness.flat().contains("settings.toml was readable by others; it is owner-only (0600) again"));
    assert_eq!(raven_store::fsx::mode(&harness.settings_path()), Some(0o600));
}

#[test]
fn colon_settings_opens_settings_toml_from_any_page() {
    let mut harness = Harness::new(100, 30);
    harness.ex("settings");
    assert_eq!(harness.edits, 1);
    harness.new_note();
    harness.ex("settings");
    assert_eq!(harness.edits, 2);
    assert_eq!(harness.pages(), ["list", "new note (1)"], "the editor is where it was");
    harness.run_command("settings.edit");
    assert_eq!(harness.edits, 3);
    assert!(raven_tui::commands::find("settings.open").is_none(), "there is no settings screen");
}

// --- phase 9: the handwritten page preview on the API ---------------------------------------
//
// The server hands the handwritten pane its page previews as URLs on our API
// (`/api/hnotes/{id}/pages/{pid}/blobs/preview?v=…`), which the token guard covers. The remote
// thread fetches them with the token; a device without one fetches plainly.

mod previews {
    use raven_testkit::FakeApi;
    use raven_testkit::fake_api::{Call, Reply};
    use serde_json::json;

    use super::{TOKEN, bearer};
    use crate::hnotes::{PAPER, open_hnote, page_png};
    use crate::support::{Env, Harness};

    const PREVIEW_PATH: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview?v=2026-09-03";

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Guard {
        All,
        Preview,
        None,
    }

    fn launch(token: Option<&str>, guard: Guard) -> (FakeApi, Harness) {
        let api = FakeApi::start();
        api.remote(|remote| {
            remote.set_hnotes(vec![json!({ "id": "hn-a", "title": "Whiteboard", "previewUrl": null, "isPinned": false,
                "layout": "pages", "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })]);
            remote.set_pages("hn-a", vec![crate::hnotes::page("p1", 0, Some(&format!("{{origin}}{PREVIEW_PATH}")))]);
            remote.set_blob(PREVIEW_PATH.split('?').next().unwrap_or_default(), "image/png", page_png());
        });
        api.script(move |call| {
            let guarded =
                guard == Guard::All || (guard == Guard::Preview && call.url.starts_with(PREVIEW_PATH));
            (guarded && call.authorization != bearer())
                .then(|| Reply::error(401, "UNAUTHORIZED", "missing or invalid api token"))
        });
        let mut harness = Harness::with_notes(120, 40, &[]);
        harness.connect(&Env { api_token: token.map(str::to_owned), ..Env::pinned(&api) });
        open_hnote(&mut harness, "Whiteboard");
        (api, harness)
    }

    fn preview_calls(api: &FakeApi) -> Vec<Call> {
        api.calls().into_iter().filter(|call| call.url.starts_with(PREVIEW_PATH)).collect()
    }

    /// The picture is decoded (612 pixels wide) and its paper is on screen.
    fn rendered(harness: &mut Harness) -> bool {
        let painted = !harness.coloured(PAPER).is_empty();
        let decoded = harness.app.attach.info.iter().any(|(src, info)| {
            src.starts_with(raven_tui::hnotes::PREVIEW_SOURCE)
                && matches!(info, Ok(raven_tui::attach::worker::Info::Image { width: 612, .. }))
        });
        decoded && painted
    }

    #[test]
    fn a_handwritten_page_preview_on_the_api_is_fetched_with_the_stored_token_and_renders() {
        let (api, mut harness) = launch(Some(TOKEN), Guard::All);
        assert!(rendered(&mut harness), "{}", harness.screen());
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].authorization, bearer());
        // The retry after a failure is a fresh, still-authenticated request.
        harness.key(crossterm::event::KeyCode::Char('r'));
        assert!(rendered(&mut harness));
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 2);
        assert!(calls[1].url.contains("retry=1"), "{}", calls[1].url);
        assert_eq!(calls[1].authorization, bearer());
        assert!(harness.blocked().is_empty());
    }

    #[test]
    fn without_a_token_the_preview_is_fetched_plainly_and_still_renders_against_an_open_server() {
        let (api, mut harness) = launch(None, Guard::None);
        assert!(rendered(&mut harness));
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].authorization, None);
    }

    #[test]
    fn a_preview_the_server_rejects_shows_the_retry_placeholder_not_a_broken_image() {
        let (api, mut harness) = launch(None, Guard::Preview);
        let screen = harness.screen();
        assert!(screen.contains("page 1 — preview could not load"), "{screen}");
        assert!(screen.contains("[ retry page 1 ]"));
        assert!(harness.coloured(PAPER).is_empty());
        assert_eq!(preview_calls(&api).len(), 1);
    }
}
