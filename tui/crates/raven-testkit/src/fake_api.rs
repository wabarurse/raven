//! The fake API: an HTTP server on a loopback port that answers like the Go one.
//!
//! Its sync routes are an in-memory model of `backend/internal/sync/service.go` — a revision
//! cursor, Last-Write-Wins on `updatedAt`, and the "(conflict copy …)" note that keeps text a
//! concurrent edit displaced — the same model the desktop's `e2e/sync-conflict.spec.ts` serves
//! through Playwright routes. Around it are the knobs the scripted runs need: every call is
//! recorded with its `Authorization` header, a required token answers 401 like
//! `RequireAPIToken`, a push can be held open mid-flight, the server can go down, and a script
//! can answer any request itself (the `vi.stubGlobal('fetch', …)` of `sync.test.ts`).
//!
//! Std only: one thread per connection, `Connection: close` on every answer.

use std::collections::BTreeMap;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{Shutdown, TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use serde_json::{Value, json};

/// One request the server received.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Call {
    pub method: String,
    /// Path and query, as sent.
    pub url: String,
    /// The `Authorization` header, if one was sent.
    pub authorization: Option<String>,
    /// The `Accept` header, if one was sent (Google's start route answers JSON only to it).
    pub accept: Option<String>,
    pub body: Vec<u8>,
}

impl Call {
    pub fn path(&self) -> &str {
        self.url.split('?').next().unwrap_or_default()
    }

    /// The body as JSON (`null` when it is not).
    pub fn json(&self) -> Value {
        serde_json::from_slice(&self.body).unwrap_or(Value::Null)
    }
}

/// An answer a script gives instead of the model's.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reply {
    pub status: u16,
    pub content_type: String,
    pub body: Vec<u8>,
}

impl Reply {
    /// `200 {"data": …}`, the API's envelope.
    pub fn data(data: Value) -> Self {
        Self::json(200, &json!({ "data": data }))
    }

    pub fn json(status: u16, body: &Value) -> Self {
        Self { status, content_type: "application/json".to_owned(), body: body.to_string().into_bytes() }
    }

    /// The API's error body (`AppError`): `{code, message}`.
    pub fn error(status: u16, code: &str, message: &str) -> Self {
        Self::json(status, &json!({ "code": code, "message": message }))
    }

    pub fn bytes(content_type: &str, body: Vec<u8>) -> Self {
        Self { status: 200, content_type: content_type.to_owned(), body }
    }

    /// The router's plain-text 404.
    pub fn not_found() -> Self {
        Self { status: 404, content_type: "text/plain".to_owned(), body: b"404 page not found\n".to_vec() }
    }
}

/// A note as the server holds it: the wire fields, plus the revision that last wrote it.
#[derive(Clone, Debug, PartialEq)]
pub struct ServerNote {
    pub revision: u64,
    /// `id, title, content, isPinned, isPublic, isDeleted, createdAt, updatedAt`.
    pub wire: Value,
}

impl ServerNote {
    fn text(&self, key: &str) -> &str {
        self.wire[key].as_str().unwrap_or_default()
    }
    pub fn id(&self) -> &str {
        self.text("id")
    }
    pub fn title(&self) -> &str {
        self.text("title")
    }
    pub fn content(&self) -> &str {
        self.text("content")
    }
    pub fn updated_at(&self) -> &str {
        self.text("updatedAt")
    }
    pub fn is_deleted(&self) -> bool {
        self.wire["isDeleted"].as_bool().unwrap_or(false)
    }
}

type Script = Box<dyn FnMut(&Call) -> Option<Reply> + Send>;

#[derive(Default)]
struct State {
    calls: Vec<Call>,
    token: Option<String>,
    down: bool,
    revision: u64,
    notes: BTreeMap<String, ServerNote>,
    files: BTreeMap<String, (u64, Value)>,
    blobs: BTreeMap<String, Vec<u8>>,
    /// The note lists of every push, in order.
    pushes: Vec<Vec<Value>>,
    held: bool,
    /// Handwritten notes, links and connections (phase 9): `fake_remote.rs`.
    remote: crate::fake_remote::Remote,
}

struct Shared {
    state: Mutex<State>,
    released: Condvar,
    script: Mutex<Option<Arc<Mutex<Script>>>>,
    stopping: AtomicBool,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// The server. It stops when dropped.
pub struct FakeApi {
    shared: Arc<Shared>,
    port: u16,
}

/// `Date.parse` for the timestamps the clients and the server exchange (RFC 3339, UTC, any
/// number of fraction digits). Milliseconds since the epoch; 0 for anything else.
pub fn parse_iso(text: &str) -> i64 {
    let digits = |from: usize, to: usize| text.get(from..to).and_then(|part| part.parse::<i64>().ok());
    let (Some(year), Some(month), Some(day), Some(hour), Some(minute), Some(second)) =
        (digits(0, 4), digits(5, 7), digits(8, 10), digits(11, 13), digits(14, 16), digits(17, 19))
    else {
        return 0;
    };
    let fraction: String = text[19..]
        .strip_prefix('.')
        .map(|rest| rest.chars().take_while(char::is_ascii_digit).chain("000".chars()).take(3).collect())
        .unwrap_or_else(|| "0".to_owned());
    // Days from the civil date (Howard Hinnant's algorithm).
    let y = if month <= 2 { year - 1 } else { year };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let doy = (153 * (if month > 2 { month - 3 } else { month + 9 }) + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    ((days * 24 + hour) * 60 + minute) * 60_000 + second * 1000 + fraction.parse::<i64>().unwrap_or(0)
}

pub(crate) fn now_iso() -> String {
    let ms = SystemTime::now().duration_since(UNIX_EPOCH).map_or(0, |elapsed| elapsed.as_millis() as i64);
    raven_core::time::iso_from_millis(ms)
}

pub(crate) fn query_value(url: &str, key: &str) -> Option<String> {
    let query = url.split_once('?')?.1;
    query.split('&').find_map(|pair| {
        let (name, value) = pair.split_once('=').unwrap_or((pair, ""));
        (name == key).then(|| percent_decode(value))
    })
}

fn percent_decode(text: &str) -> String {
    let bytes = text.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut at = 0;
    while at < bytes.len() {
        let hex = (bytes[at] == b'%')
            .then(|| text.get(at + 1..at + 3).and_then(|pair| u8::from_str_radix(pair, 16).ok()))
            .flatten();
        match hex {
            Some(byte) => {
                out.push(byte);
                at += 3;
            }
            None => {
                out.push(bytes[at]);
                at += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

impl State {
    fn record_note(&mut self, mut wire: Value) {
        self.revision += 1;
        if let Some(fields) = wire.as_object_mut() {
            fields.remove("baseUpdatedAt");
            for key in ["isPinned", "isPublic", "isDeleted"] {
                fields.entry(key).or_insert(Value::Bool(false));
            }
        }
        let id = wire["id"].as_str().unwrap_or_default().to_owned();
        self.notes.insert(id, ServerNote { revision: self.revision, wire });
    }

    fn pull(&self, cursor: u64) -> Value {
        let notes: Vec<&Value> =
            self.notes.values().filter(|note| note.revision > cursor).map(|note| &note.wire).collect();
        let files: Vec<&Value> =
            self.files.values().filter(|(revision, _)| *revision > cursor).map(|(_, file)| file).collect();
        json!({ "cursor": self.revision.to_string(), "serverTime": now_iso(), "notes": notes, "files": files })
    }

    /// `service.go` `Push`, note for note.
    fn push(&mut self, body: &Value, origin: &str) -> Value {
        let now = now_iso();
        let empty = Vec::new();
        let incoming = body["notes"].as_array().unwrap_or(&empty);
        let mut applied_notes = 0;
        let mut canonical = Vec::new();
        for note in incoming {
            let id = note["id"].as_str().unwrap_or_default().to_owned();
            let updated = parse_iso(note["updatedAt"].as_str().unwrap_or_default());
            let old = self.notes.get(&id).cloned();
            if let Some(old) = &old {
                let base = note["baseUpdatedAt"].as_str();
                let old_updated = parse_iso(old.updated_at());
                // A newer edit based on an older revision displaces server text: keep a copy.
                let differs = old.content() != note["content"].as_str().unwrap_or_default()
                    || note["title"].as_str().is_some_and(|title| title != old.title())
                    || note["isDeleted"].as_bool().unwrap_or(false);
                if base.is_some_and(|base| parse_iso(base) != old_updated)
                    && updated > old_updated
                    && !old.is_deleted()
                    && differs
                {
                    let stamp = now.replace('T', " ").replace(':', "-").replace('Z', "");
                    let copy = json!({
                        "id": format!("copy-{}", self.revision),
                        "title": format!("{} (conflict copy {stamp})", old.title()),
                        "content": old.content(),
                        "isPinned": false, "isPublic": false, "isDeleted": false,
                        "createdAt": now, "updatedAt": now,
                    });
                    self.record_note(copy);
                }
            }
            if old.as_ref().is_none_or(|old| updated > parse_iso(old.updated_at())) {
                let mut row = note.clone();
                // `COALESCE($8, (SELECT title …), '')`: a push without a title keeps the server's.
                if row["title"].is_null() {
                    row["title"] = json!(old.as_ref().map_or("", |old| old.title()));
                }
                self.record_note(row);
                applied_notes += 1;
            }
            canonical.push(self.notes[&id].wire.clone());
        }
        let mut applied_files = 0;
        for file in body["files"].as_array().unwrap_or(&empty) {
            let id = file["id"].as_str().unwrap_or_default().to_owned();
            let updated = parse_iso(file["updatedAt"].as_str().unwrap_or_default());
            let newer = self
                .files
                .get(&id)
                .is_none_or(|(_, old)| updated > parse_iso(old["updatedAt"].as_str().unwrap_or_default()));
            if newer {
                self.revision += 1;
                let thumbnail = file["hasThumbnail"]
                    .as_bool()
                    .unwrap_or(false)
                    .then(|| format!("{origin}/api/files/{id}/thumbnail"));
                let row = json!({
                    "id": id, "name": file["name"], "mimeType": file["mimeType"], "sizeBytes": file["sizeBytes"],
                    "url": format!("{origin}/api/files/{id}/content"), "thumbnailUrl": thumbnail,
                    "isPinned": file["isPinned"], "isDeleted": file["isDeleted"],
                    "createdAt": file["createdAt"], "updatedAt": file["updatedAt"],
                });
                self.files.insert(id, (self.revision, row));
                applied_files += 1;
            }
        }
        json!({ "serverTime": now, "applied": { "notes": applied_notes, "files": applied_files }, "notes": canonical })
    }
}

impl FakeApi {
    /// Starts the server on a free loopback port.
    #[allow(clippy::new_without_default)]
    pub fn start() -> Self {
        let listener = TcpListener::bind(("127.0.0.1", 0)).expect("a loopback port is free");
        let port = listener.local_addr().expect("the listener has an address").port();
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            released: Condvar::new(),
            script: Mutex::new(None),
            stopping: AtomicBool::new(false),
        });
        let accepting = Arc::clone(&shared);
        std::thread::Builder::new()
            .name("fake-api".to_owned())
            .spawn(move || {
                for stream in listener.incoming() {
                    if accepting.stopping.load(Ordering::SeqCst) {
                        break;
                    }
                    let Ok(stream) = stream else { continue };
                    let shared = Arc::clone(&accepting);
                    let _ = std::thread::Builder::new()
                        .name("fake-api-connection".to_owned())
                        .spawn(move || serve(&shared, stream, port));
                }
            })
            .expect("the fake API thread starts");
        Self { shared, port }
    }

    /// `http://127.0.0.1:<port>` — what `RAVEN_TEST_API_URL` is set to.
    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    pub fn port(&self) -> u16 {
        self.port
    }

    /// From now on `/api/*` needs `Authorization: Bearer <token>` and answers 401 otherwise
    /// (the server with `RAVEN_API_TOKEN` set). `None` opens it again.
    pub fn require_token(&self, token: Option<&str>) {
        self.shared.state().token = token.map(str::to_owned);
    }

    /// Down: connections are closed without an answer, as an unreachable server looks.
    pub fn set_down(&self, down: bool) {
        self.shared.state().down = down;
    }

    /// Answers requests itself where it returns `Some`; the model answers the rest. The script
    /// runs on a connection thread with the server's state unlocked.
    pub fn script(&self, script: impl FnMut(&Call) -> Option<Reply> + Send + 'static) {
        let script: Script = Box::new(script);
        *self.shared.script.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) =
            Some(Arc::new(Mutex::new(script)));
    }

    pub fn clear_script(&self) {
        *self.shared.script.lock().unwrap_or_else(|poisoned| poisoned.into_inner()) = None;
    }

    pub fn calls(&self) -> Vec<Call> {
        self.shared.state().calls.clone()
    }

    /// The calls to `/api/…`.
    pub fn api_calls(&self) -> Vec<Call> {
        self.calls().into_iter().filter(|call| call.url.starts_with("/api/")).collect()
    }

    /// Another device's write: the note lands on the server as given (`id`, `title`,
    /// `content`, `createdAt`, `updatedAt`, …) under a new revision.
    pub fn seed(&self, note: Value) {
        self.shared.state().record_note(note);
    }

    pub fn note(&self, id: &str) -> Option<ServerNote> {
        self.shared.state().notes.get(id).cloned()
    }

    pub fn notes(&self) -> Vec<ServerNote> {
        let mut notes: Vec<ServerNote> = self.shared.state().notes.values().cloned().collect();
        notes.sort_by_key(|note| note.revision);
        notes
    }

    pub fn file(&self, id: &str) -> Option<Value> {
        self.shared.state().files.get(id).map(|(_, file)| file.clone())
    }

    /// The bytes uploaded for a file (`PUT /api/sync/files/{id}/blob`).
    pub fn blob(&self, id: &str) -> Option<Vec<u8>> {
        self.shared.state().blobs.get(id).cloned()
    }

    /// Puts a file on the server as another device would have: its row and its bytes.
    pub fn seed_file(&self, id: &str, name: &str, mime_type: &str, bytes: &[u8], updated_at: &str) {
        let origin = self.url();
        let mut state = self.shared.state();
        state.revision += 1;
        let row = json!({
            "id": id, "name": name, "mimeType": mime_type, "sizeBytes": bytes.len(),
            "url": format!("{origin}/api/files/{id}/content"), "thumbnailUrl": null,
            "isPinned": false, "isDeleted": false, "createdAt": updated_at, "updatedAt": updated_at,
        });
        let revision = state.revision;
        state.files.insert(id.to_owned(), (revision, row));
        state.blobs.insert(id.to_owned(), bytes.to_vec());
    }

    /// The handwritten notes, links and connections the server holds (phase 9), to seed or read.
    pub fn remote<R>(&self, f: impl FnOnce(&mut crate::fake_remote::Remote) -> R) -> R {
        f(&mut self.shared.state().remote)
    }

    /// The server's revision: what a caught-up client's cursor reads.
    pub fn revision(&self) -> u64 {
        self.shared.state().revision
    }

    /// The note lists of every push received, in order (recorded before a hold).
    pub fn pushes(&self) -> Vec<Vec<Value>> {
        self.shared.state().pushes.clone()
    }

    /// Pushes from now on wait, received but unanswered, until [`release`](Self::release).
    pub fn hold(&self) {
        self.shared.state().held = true;
    }

    pub fn release(&self) {
        self.shared.state().held = false;
        self.shared.released.notify_all();
    }

    /// Waits until `ready` holds for the server's state as a test sees it.
    pub fn wait_for(&self, what: &str, ready: impl Fn(&Self) -> bool) {
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        while !ready(self) {
            assert!(std::time::Instant::now() < deadline, "timed out waiting for {what}");
            std::thread::sleep(Duration::from_millis(10));
        }
    }
}

impl Drop for FakeApi {
    fn drop(&mut self) {
        self.shared.stopping.store(true, Ordering::SeqCst);
        self.release();
        // Wake the accept loop so it sees the flag.
        let _ = TcpStream::connect(("127.0.0.1", self.port));
    }
}

fn read_request(stream: &TcpStream) -> Option<Call> {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    let mut parts = line.split_whitespace();
    let (method, url) = (parts.next()?.to_owned(), parts.next()?.to_owned());
    let mut authorization = None;
    let mut accept = None;
    let mut length = 0usize;
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).ok()? == 0 || header.trim().is_empty() {
            break;
        }
        let Some((name, value)) = header.split_once(':') else { continue };
        match name.trim().to_ascii_lowercase().as_str() {
            "authorization" => authorization = Some(value.trim().to_owned()),
            "accept" => accept = Some(value.trim().to_owned()),
            "content-length" => length = value.trim().parse().ok()?,
            _ => {}
        }
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).ok()?;
    Some(Call { method, url, authorization, accept, body })
}

fn write_reply(mut stream: &TcpStream, reply: &Reply) {
    let reason = match reply.status {
        200 => "OK",
        201 => "Created",
        302 => "Found",
        401 => "Unauthorized",
        404 => "Not Found",
        _ => "Status",
    };
    let head = format!(
        "HTTP/1.1 {} {reason}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        reply.status,
        reply.content_type,
        reply.body.len()
    );
    let _ = stream.write_all(head.as_bytes()).and_then(|()| stream.write_all(&reply.body));
    let _ = stream.flush();
}

fn serve(shared: &Shared, stream: TcpStream, port: u16) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let Some(call) = read_request(&stream) else { return };
    if shared.stopping.load(Ordering::SeqCst) {
        return;
    }
    {
        let mut state = shared.state();
        state.calls.push(call.clone());
        if state.down {
            drop(state);
            let _ = stream.shutdown(Shutdown::Both);
            return;
        }
    }
    // The slot's lock is let go before the script runs, so a script may replace itself.
    let script = shared.script.lock().unwrap_or_else(|poisoned| poisoned.into_inner()).clone();
    let scripted =
        script.and_then(|script| (script.lock().unwrap_or_else(|poisoned| poisoned.into_inner()))(&call));
    let reply = scripted.unwrap_or_else(|| answer(shared, &call, port));
    write_reply(&stream, &reply);
}

fn answer(shared: &Shared, call: &Call, port: u16) -> Reply {
    let origin = format!("http://127.0.0.1:{port}");
    let path = call.path().to_owned();
    let mut state = shared.state();
    if path == "/health" {
        return Reply::data(json!({ "status": "ok" }));
    }
    // `publicAPIPaths`: file content and thumbnails stay open for the share pages.
    let public =
        path.starts_with("/api/files/") && (path.ends_with("/content") || path.ends_with("/thumbnail"));
    if path.starts_with("/api/")
        && !public
        && let Some(token) = &state.token
        && call.authorization.as_deref() != Some(&format!("Bearer {token}"))
    {
        return Reply::error(401, "UNAUTHORIZED", "missing or invalid api token");
    }
    let segments: Vec<&str> = path.trim_matches('/').split('/').collect();
    match (call.method.as_str(), segments.as_slice()) {
        ("GET", ["api", "sync", "pull"]) => {
            let cursor = query_value(&call.url, "cursor").and_then(|raw| raw.parse().ok()).unwrap_or(0);
            Reply::data(state.pull(cursor))
        }
        ("POST", ["api", "sync", "push"]) => {
            let body = call.json();
            state.pushes.push(body["notes"].as_array().cloned().unwrap_or_default());
            while state.held && !shared.stopping.load(Ordering::SeqCst) {
                state = shared.released.wait(state).unwrap_or_else(|poisoned| poisoned.into_inner());
            }
            Reply::data(state.push(&body, &origin))
        }
        ("PUT", ["api", "sync", "files", id, "blob"]) => {
            if call.body.is_empty() {
                return Reply::error(400, "VALIDATION", "blob body is empty");
            }
            let ext = query_value(&call.url, "ext").unwrap_or_default();
            state.blobs.insert((*id).to_owned(), call.body.clone());
            Reply::data(json!({ "key": format!("files/{id}/original.{ext}"), "hasThumbnail": false }))
        }
        ("GET", ["api", "files", id, "content"]) => match state.blobs.get(*id) {
            Some(bytes) => Reply::bytes("application/octet-stream", bytes.clone()),
            None => Reply::error(404, "NOT_FOUND", "file not found"),
        },
        (method, segments) if segments.first() == Some(&"api") => {
            match state.remote.answer(method, &segments[1..], call, &origin) {
                Some(reply) => reply,
                None => Reply::not_found(),
            }
        }
        _ => Reply {
            status: 404,
            content_type: "text/plain".to_owned(),
            body: b"404 page not found\n".to_vec(),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn timestamps_compare_like_date_parse() {
        assert_eq!(parse_iso("1970-01-01T00:00:00.000Z"), 0);
        assert_eq!(parse_iso("2026-09-15T04:00:00.000Z"), parse_iso("2026-09-15T04:00:00Z"));
        assert_eq!(parse_iso("2026-09-15T04:00:00.5Z") - parse_iso("2026-09-15T04:00:00Z"), 500);
        assert_eq!(parse_iso("2026-09-15T04:00:00.123456Z") - parse_iso("2026-09-15T04:00:00Z"), 123);
        assert_eq!(
            raven_core::time::iso_from_millis(parse_iso("2030-02-28T23:59:59.999Z")),
            "2030-02-28T23:59:59.999Z"
        );
        assert_eq!(
            raven_core::time::iso_from_millis(parse_iso("2024-03-01T00:00:00.000Z")),
            "2024-03-01T00:00:00.000Z"
        );
        assert_eq!(parse_iso("not a time"), 0);
    }

    fn note(id: &str, content: &str, updated_at: &str, base: Option<&str>) -> Value {
        json!({ "id": id, "title": "A", "content": content, "isPinned": false, "isPublic": false, "isDeleted": false,
                "createdAt": "2026-01-01T00:00:00.000Z", "updatedAt": updated_at, "baseUpdatedAt": base })
    }

    /// The rules of `service.go` `Push`: the newest write wins, a stale one is a no-op that
    /// still reports the server's row, and a concurrent edit keeps the displaced text.
    #[test]
    fn the_model_is_last_write_wins_with_a_conflict_copy() {
        let mut state = State::default();
        let first = "2026-01-01T00:00:00.000Z";
        let out = state.push(&json!({ "notes": [note("a", "one", first, None)] }), "http://h");
        assert_eq!(out["applied"]["notes"], 1);
        assert_eq!(state.pull(0)["notes"].as_array().map(Vec::len), Some(1));
        assert_eq!(state.pull(1)["notes"].as_array().map(Vec::len), Some(0));

        // Older than what the server holds: not applied, the server's row comes back.
        let out = state.push(
            &json!({ "notes": [note("a", "stale", "2025-01-01T00:00:00.000Z", Some(first))] }),
            "http://h",
        );
        assert_eq!(out["applied"]["notes"], 0);
        assert_eq!(out["notes"][0]["content"], "one");
        assert_eq!(state.notes.len(), 1);

        // Built on the server's revision: applied, no copy.
        let second = "2026-01-02T00:00:00.000Z";
        state.push(&json!({ "notes": [note("a", "two", second, Some(first))] }), "http://h");
        assert_eq!(state.notes.len(), 1);

        // Newer, but built on the revision before that one: the server's text is kept as a copy.
        let out = state.push(
            &json!({ "notes": [note("a", "three", "2026-01-03T00:00:00.000Z", Some(first))] }),
            "http://h",
        );
        assert_eq!(out["applied"]["notes"], 1);
        assert_eq!(out["notes"][0]["content"], "three");
        let titles: Vec<&str> = state.notes.values().map(ServerNote::title).collect();
        assert_eq!(titles.len(), 2);
        let copy =
            state.notes.values().find(|note| note.title().starts_with("A (conflict copy ")).expect("a copy");
        assert_eq!(copy.content(), "two");
        assert_eq!(state.revision, 4, "each write, and the copy, is a revision");
    }
}
