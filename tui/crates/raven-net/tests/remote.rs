//! Handwritten notes, links and connections against the fake API on loopback (phase 9): the
//! routes and shapes of the Go handlers, the bearer token on every call to our own origin and
//! nowhere else, and the guard refusing anything off the machine.

use raven_net::remote::{LinkBody, connections_poll_interval};
use raven_net::{ApiClient, HttpClient, Policy};
use raven_store::Secret;
use raven_testkit::FakeApi;
use raven_testkit::fake_remote::GOOGLE_CONSENT_URL;
use serde_json::json;

const TOKEN: &str = "p9-token";

fn client(api: &FakeApi, token: &str) -> ApiClient {
    ApiClient::new(HttpClient::new(Policy::LoopbackOnly).expect("a client"), &api.url(), Secret::new(token))
}

fn block_on<T>(future: impl std::future::Future<Output = T>) -> T {
    tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime").block_on(future)
}

fn seed(api: &FakeApi) {
    api.remote(|remote| {
        remote.add_hnote(json!({ "id": "hn-a", "title": "Whiteboard", "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" }));
        remote.add_hnote(json!({ "id": "hn-b", "title": null, "createdAt": "2026-09-02T00:00:00Z", "updatedAt": "2026-09-04T00:00:00Z" }));
        let page = |id: &str, position: i64, preview: Option<&str>| json!({
            "id": id, "hnoteId": "hn-a", "position": position, "previewUrl": preview, "drawingUrl": null,
            "backgroundUrl": null, "template": "blank", "images": [],
            "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z",
        });
        remote.set_pages("hn-a", vec![
            page("p2", 1, None),
            page("p1", 0, Some("{origin}/api/hnotes/hn-a/pages/p1/blobs/preview?v=1")),
        ]);
        remote.set_blob("/api/hnotes/hn-a/pages/p1/blobs/preview", "image/png", b"png bytes".to_vec());
    });
}

#[test]
fn handwritten_notes_their_pages_and_previews_come_with_the_token() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    seed(&api);
    let client = client(&api, TOKEN);
    let (list, one, pages, bytes, pinned) = block_on(async {
        let list = client.list_hnotes().await.expect("listed");
        let one = client.get_hnote("hn-a").await.expect("one");
        let pages = client.hnote_pages("hn-a").await.expect("pages");
        let url = pages[0].shown_url().expect("a preview").to_owned();
        let bytes = client.hnote_image(&url).await.expect("the preview");
        let pinned = client.bookmark_hnote("hn-a", true).await.expect("bookmarked");
        (list, one, pages, bytes, pinned)
    });
    assert_eq!(list.iter().map(|h| h.label()).collect::<Vec<_>>(), ["untitled", "Whiteboard"]);
    assert_eq!(one.label(), "Whiteboard");
    assert_eq!(pages.iter().map(|p| p.id.as_str()).collect::<Vec<_>>(), ["p1", "p2"], "position order");
    assert_eq!(
        pages[0].preview_url.as_deref(),
        Some(&*format!("{}/api/hnotes/hn-a/pages/p1/blobs/preview?v=1", api.url()))
    );
    assert_eq!(bytes, b"png bytes");
    assert!(pinned.is_pinned);
    let calls = api.api_calls();
    assert!(calls.iter().all(|call| call.authorization.as_deref() == Some("Bearer p9-token")), "{calls:?}");
    let patch = calls.iter().find(|call| call.method == "PATCH").expect("the bookmark");
    assert_eq!(patch.json(), json!({ "is_pinned": true }));
}

#[test]
fn a_missing_or_wrong_token_is_a_rejected_token() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    seed(&api);
    let error = block_on(client(&api, "wrong").list_hnotes()).expect_err("401");
    assert!(error.is_token_rejected());
    let error = block_on(client(&api, "").list_connections()).expect_err("401");
    assert!(error.is_token_rejected());
}

#[test]
fn an_image_elsewhere_never_gets_the_token_and_the_guard_keeps_it_on_the_machine() {
    let api = FakeApi::start();
    let other = FakeApi::start();
    other.remote(|remote| remote.set_blob("/api/hnotes/x/preview", "image/png", b"x".to_vec()));
    let client = client(&api, TOKEN);
    let bytes =
        block_on(client.hnote_image(&format!("{}/api/hnotes/x/preview", other.url()))).expect("fetched");
    assert_eq!(bytes, b"x");
    assert_eq!(other.calls()[0].authorization, None, "a presigned or foreign address never sees the token");
    let error = block_on(client.hnote_image("https://example.com/preview.png")).expect_err("refused");
    assert!(error.to_string().contains("only reach loopback"), "{error}");
    assert_eq!(client.http().blocked(), ["https://example.com/preview.png"]);
}

#[test]
fn links_are_listed_made_and_removed() {
    let api = FakeApi::start();
    let client = client(&api, "");
    let body = LinkBody {
        entity_a_type: "hnote".into(),
        entity_a_id: "hn-a".into(),
        entity_b_type: "note".into(),
        entity_b_id: "n1".into(),
    };
    let (made, mine, all, after) = block_on(async {
        let made = client.create_link(&body).await.expect("made");
        let mine = client.links_for("note", "n1").await.expect("for n1");
        let all = client.list_links().await.expect("all");
        client.delete_link(&made.id).await.expect("removed");
        let after = client.links_for("hnote", "hn-a").await.expect("for hn-a");
        (made, mine, all, after)
    });
    assert_eq!(made.other("hn-a"), ("note", "n1"));
    assert_eq!(mine, vec![made.clone()]);
    assert_eq!(all, vec![made]);
    assert!(after.is_empty());
    let post = api.api_calls().into_iter().find(|call| call.method == "POST").expect("posted");
    assert_eq!(
        post.json(),
        json!({ "entity_a_type": "hnote", "entity_a_id": "hn-a", "entity_b_type": "note", "entity_b_id": "n1" })
    );
    assert!(api.api_calls().iter().any(|call| call.url == "/api/links?entity_type=note&entity_id=n1"));
}

#[test]
fn google_start_asks_for_json_and_hands_back_the_consent_address_without_fetching_it() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let client = client(&api, TOKEN);
    let url = block_on(client.google_start()).expect("the consent address");
    assert_eq!(url, GOOGLE_CONSENT_URL);
    let calls = api.api_calls();
    assert_eq!(calls.len(), 1);
    assert_eq!(calls[0].accept.as_deref(), Some("application/json"));
    assert_eq!(calls[0].authorization.as_deref(), Some("Bearer p9-token"));
    assert!(
        client.http().blocked().is_empty(),
        "the consent page is opened by the user's browser, never fetched here"
    );
}

#[test]
fn connections_are_listed_and_disconnected() {
    let api = FakeApi::start();
    api.remote(|remote| {
        remote.connect(json!({ "id": "c1", "application": "google", "scopes": ["a", "b"], "displayName": "me@example.com",
            "tokenExpiresAt": null, "workspace": null, "createdAt": "2026-09-05T00:00:00Z", "updatedAt": "2026-09-05T00:00:00Z" }));
    });
    let client = client(&api, "");
    let (before, after) = block_on(async {
        let before = client.list_connections().await.expect("listed");
        client.delete_connection("c1").await.expect("disconnected");
        (before, client.list_connections().await.expect("listed again"))
    });
    assert_eq!(before[0].display_name.as_deref(), Some("me@example.com"));
    assert_eq!(before[0].scopes, ["a", "b"]);
    assert!(after.is_empty());
    assert_eq!(connections_poll_interval(Some(("google", 0)), Some(&before), 5), None);
    assert_eq!(connections_poll_interval(Some(("google", 0)), Some(&after), 5), Some(2_000));
}
