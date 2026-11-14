//! The fake API's server-held data (phase 9): handwritten notes and their pages, the links of
//! `/api/links`, and the connections of `/api/connections`, with Google's start route.
//!
//! The routes and shapes are the Go handlers' (`backend/internal/{hnotes,links,connections}`):
//! the JSON is camelCase, wrapped in `{data: …}`, a create answers 201, a missing row is
//! `404 NOT_FOUND`. What the tests seed is served as given, with every `{origin}` in a string
//! replaced by the server's own address — the backend writes its public base into preview URLs.
//! Rows are kept in the order the backend lists them: handwritten notes bookmarked first, then
//! newest first; links and connections newest first.

use std::collections::BTreeMap;

use serde_json::{Value, json};

use crate::fake_api::{Call, Reply, now_iso, query_value};

/// What the desktop harness answers for Google's consent page (`GOOGLE_CONSENT_URL` in
/// `desktop/e2e/harness.ts`). Only ever recorded as an address to open; nothing fetches it.
pub const GOOGLE_CONSENT_URL: &str = "https://accounts.google.com/o/oauth2/auth?state=e2e";

#[derive(Default)]
pub struct Remote {
    hnotes: Vec<Value>,
    pages: BTreeMap<String, Vec<Value>>,
    /// Bytes by URL path (`/api/hnotes/{id}/pages/{page}/blobs/preview`), with their type.
    blobs: BTreeMap<String, (String, Vec<u8>)>,
    links: Vec<Value>,
    next_link: u64,
    connections: Vec<Value>,
    consent_url: Option<String>,
}

fn with_origin(value: &Value, origin: &str) -> Value {
    match value {
        Value::String(text) => Value::String(text.replace("{origin}", origin)),
        Value::Array(items) => Value::Array(items.iter().map(|item| with_origin(item, origin)).collect()),
        Value::Object(fields) => {
            Value::Object(fields.iter().map(|(key, item)| (key.clone(), with_origin(item, origin))).collect())
        }
        other => other.clone(),
    }
}

fn id_of(value: &Value) -> &str {
    value["id"].as_str().unwrap_or_default()
}

fn not_found(what: &str) -> Reply {
    Reply::error(404, "NOT_FOUND", &format!("{what} not found"))
}

impl Remote {
    // --- what a test seeds and reads ------------------------------------------------------------

    /// A handwritten note as the iPad left it: `id, title, previewUrl, isPinned, layout,
    /// createdAt, updatedAt` (missing `layout` reads as `pages`).
    pub fn add_hnote(&mut self, mut hnote: Value) {
        if let Some(fields) = hnote.as_object_mut() {
            fields.entry("layout").or_insert(json!("pages"));
            fields.entry("isPinned").or_insert(json!(false));
            fields.entry("previewUrl").or_insert(Value::Null);
        }
        self.hnotes.retain(|other| id_of(other) != id_of(&hnote));
        self.hnotes.push(hnote);
    }

    /// Replaces the list of handwritten notes.
    pub fn set_hnotes(&mut self, hnotes: Vec<Value>) {
        self.hnotes.clear();
        for hnote in hnotes {
            self.add_hnote(hnote);
        }
    }

    pub fn hnotes(&self) -> Vec<Value> {
        self.hnotes.clone()
    }

    /// The pages of a handwritten note, in any order (the server lists them by position).
    pub fn set_pages(&mut self, hnote: &str, pages: Vec<Value>) {
        self.pages.insert(hnote.to_owned(), pages);
    }

    /// Bytes the server serves at `path` (for example a page preview).
    pub fn set_blob(&mut self, path: &str, content_type: &str, bytes: Vec<u8>) {
        self.blobs.insert(path.to_owned(), (content_type.to_owned(), bytes));
    }

    pub fn links(&self) -> Vec<Value> {
        self.links.clone()
    }

    /// A link another device made.
    pub fn add_link(&mut self, link: Value) {
        self.links.insert(0, link);
    }

    pub fn connections(&self) -> Vec<Value> {
        self.connections.clone()
    }

    /// The OAuth callback ran: the account is connected from now on.
    pub fn connect(&mut self, connection: Value) {
        let application = connection["application"].clone();
        self.connections.retain(|other| other["application"] != application);
        self.connections.insert(0, connection);
    }

    /// What `/api/connections/google/start` hands out instead of [`GOOGLE_CONSENT_URL`].
    pub fn set_consent_url(&mut self, url: &str) {
        self.consent_url = Some(url.to_owned());
    }

    // --- the routes -----------------------------------------------------------------------------

    fn hnote_list(&self) -> Vec<Value> {
        let mut list = self.hnotes.clone();
        // `ORDER BY is_pinned DESC, created_at DESC`.
        list.sort_by(|a, b| {
            let pinned = |v: &Value| v["isPinned"].as_bool().unwrap_or(false);
            let created = |v: &Value| v["createdAt"].as_str().unwrap_or_default().to_owned();
            pinned(b).cmp(&pinned(a)).then_with(|| created(b).cmp(&created(a)))
        });
        list
    }

    /// Answers `/api/<segments>`; `None` is the router's 404.
    pub fn answer(&mut self, method: &str, segments: &[&str], call: &Call, origin: &str) -> Option<Reply> {
        let reply = match (method, segments) {
            ("GET", ["hnotes"]) => Reply::data(with_origin(&Value::Array(self.hnote_list()), origin)),
            ("GET", ["hnotes", id]) => match self.hnotes.iter().find(|h| id_of(h) == *id) {
                Some(hnote) => Reply::data(with_origin(hnote, origin)),
                None => not_found("hnote"),
            },
            ("PATCH", ["hnotes", id]) => {
                let body = call.json();
                let Some(hnote) = self.hnotes.iter_mut().find(|h| id_of(h) == *id) else {
                    return Some(not_found("hnote"));
                };
                if let Some(pinned) = body["is_pinned"].as_bool() {
                    hnote["isPinned"] = json!(pinned);
                }
                if let Some(title) = body.get("title") {
                    hnote["title"] = title.clone();
                }
                Reply::data(with_origin(hnote, origin))
            }
            ("GET", ["hnotes", id, "pages"]) => {
                if !self.hnotes.iter().any(|h| id_of(h) == *id) {
                    return Some(not_found("hnote"));
                }
                let mut pages = self.pages.get(*id).cloned().unwrap_or_default();
                pages.sort_by_key(|page| page["position"].as_i64().unwrap_or(0));
                Reply::data(with_origin(&Value::Array(pages), origin))
            }
            ("GET", ["hnotes", ..]) => match self.blobs.get(call.path()) {
                Some((content_type, bytes)) => Reply::bytes(content_type, bytes.clone()),
                None => not_found("blob"),
            },
            ("GET", ["links"]) => {
                let kind = query_value(&call.url, "entity_type");
                let id = query_value(&call.url, "entity_id");
                let rows: Vec<Value> = match (kind, id) {
                    (Some(kind), Some(id)) => self
                        .links
                        .iter()
                        .filter(|link| {
                            (link["entityAType"] == kind.as_str() && link["entityAId"] == id.as_str())
                                || (link["entityBType"] == kind.as_str() && link["entityBId"] == id.as_str())
                        })
                        .cloned()
                        .collect(),
                    _ => self.links.clone(),
                };
                Reply::data(Value::Array(rows))
            }
            ("POST", ["links"]) => {
                let body = call.json();
                let field = |key: &str| body[key].as_str().unwrap_or_default().to_owned();
                let (a_type, a_id, b_type, b_id) = (
                    field("entity_a_type"),
                    field("entity_a_id"),
                    field("entity_b_type"),
                    field("entity_b_id"),
                );
                if [&a_type, &a_id, &b_type, &b_id].iter().any(|value| value.is_empty()) {
                    return Some(Reply::error(400, "VALIDATION", "every entity field is required"));
                }
                self.next_link += 1;
                let link = json!({
                    "id": format!("link-{}", self.next_link),
                    "entityAType": a_type, "entityAId": a_id, "entityBType": b_type, "entityBId": b_id,
                    "createdAt": now_iso(),
                });
                self.links.insert(0, link.clone());
                Reply::json(201, &json!({ "data": link }))
            }
            ("DELETE", ["links", id]) => {
                let before = self.links.len();
                self.links.retain(|link| id_of(link) != *id);
                if self.links.len() == before { not_found("link") } else { Reply::data(json!({ "id": id })) }
            }
            ("GET", ["connections"]) => Reply::data(Value::Array(self.connections.clone())),
            ("GET", ["connections", "google", "start"]) => {
                let url = self.consent_url.clone().unwrap_or_else(|| GOOGLE_CONSENT_URL.to_owned());
                if call.accept.as_deref().is_some_and(|accept| accept.contains("application/json")) {
                    Reply::data(json!({ "url": url }))
                } else {
                    // The browser's form: a redirect. (No `Location` here: the fake writes no
                    // extra headers, and the app always asks for JSON.)
                    Reply { status: 302, content_type: "text/plain".to_owned(), body: url.into_bytes() }
                }
            }
            ("DELETE", ["connections", id]) => {
                let before = self.connections.len();
                self.connections.retain(|row| id_of(row) != *id);
                if self.connections.len() == before {
                    not_found("connection")
                } else {
                    Reply::data(json!({ "id": id }))
                }
            }
            _ => return None,
        };
        Some(reply)
    }
}
