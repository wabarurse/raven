//! The fake OpenAI API: an HTTP server on a loopback port that answers the two routes ✦ refine
//! uses, the way `api.openai.com` does — `GET /v1/models/{id}` (the free request that proves a
//! key can use the model) and `POST /v1/responses` with `stream: true` (one completion, as the
//! Responses API's server-sent events). It is what `RAVEN_TEST_OPENAI_URL` points at in every
//! test that refines; no test reaches the real API.
//!
//! The knobs: the replies to give in order, a key that is refused, the models that exist, an
//! HTTP failure for the key check or the completions, a different end for the stream
//! (`response.incomplete`, `error`, or none at all), and a gate that holds every request until
//! the test lets go. Every call is recorded with its `Authorization` header and its body.
//!
//! Std only: one thread per connection, `Connection: close` on every answer.

use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::Duration;

use serde_json::{Value, json};

/// The model the fake knows from the start (the app's default, v2 plan D1).
pub const KNOWN_MODEL: &str = "gpt-6-luna";

/// One request the server received.
#[derive(Clone, Debug, PartialEq)]
pub struct OpenAiCall {
    pub method: String,
    pub path: String,
    /// The `Authorization` header, if one was sent.
    pub authorization: Option<String>,
    /// The body as JSON (`null` when it is not).
    pub body: Value,
}

impl OpenAiCall {
    /// A completion (`POST /v1/responses`), not the key check.
    pub fn is_completion(&self) -> bool {
        self.method == "POST" && self.path == "/v1/responses"
    }

    /// The key of a `Bearer` authorization.
    pub fn api_key(&self) -> Option<&str> {
        self.authorization.as_deref()?.strip_prefix("Bearer ")
    }

    /// The `instructions` field: the refine rules.
    pub fn instructions(&self) -> &str {
        self.body["instructions"].as_str().unwrap_or_default()
    }

    /// The roles of the `input` turns, in order.
    pub fn roles(&self) -> Vec<String> {
        let turns = self.body["input"].as_array().cloned().unwrap_or_default();
        turns.iter().map(|turn| turn["role"].as_str().unwrap_or_default().to_owned()).collect()
    }

    /// The last turn's text: the prompt holding the note.
    pub fn prompt(&self) -> String {
        let turns = self.body["input"].as_array().cloned().unwrap_or_default();
        turns.last().and_then(|turn| turn["content"].as_str()).unwrap_or_default().to_owned()
    }
}

struct State {
    calls: Vec<OpenAiCall>,
    replies: VecDeque<String>,
    refused: Vec<String>,
    models: Vec<String>,
    held: bool,
    /// Requests waiting at the gate.
    waiting: usize,
    /// input, cached, output.
    usage: (u64, u64, u64),
    /// An HTTP status every completion answers with instead of a stream.
    failing: Option<(u16, String)>,
    /// An HTTP status every key check answers with.
    failing_checks: Option<(u16, String)>,
    /// What a stream ends with instead of `response.completed` (`Some(None)`: it just stops).
    ending: Option<Option<String>>,
}

struct Shared {
    state: Mutex<State>,
    released: Condvar,
    stopping: AtomicBool,
}

impl Shared {
    fn state(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|poisoned| poisoned.into_inner())
    }
}

/// The server. It stops when dropped.
pub struct FakeOpenAi {
    shared: Arc<Shared>,
    port: u16,
}

impl FakeOpenAi {
    /// Starts the server on a free loopback port.
    #[allow(clippy::new_without_default)]
    pub fn start() -> Self {
        let listener = TcpListener::bind(("127.0.0.1", 0)).expect("a loopback port is free");
        let port = listener.local_addr().expect("the listener has an address").port();
        let shared = Arc::new(Shared {
            state: Mutex::new(State {
                calls: Vec::new(),
                replies: VecDeque::new(),
                refused: Vec::new(),
                models: vec![KNOWN_MODEL.to_owned()],
                held: false,
                waiting: 0,
                usage: (1712, 0, 1540),
                failing: None,
                failing_checks: None,
                ending: None,
            }),
            released: Condvar::new(),
            stopping: AtomicBool::new(false),
        });
        let accepting = Arc::clone(&shared);
        std::thread::Builder::new()
            .name("fake-openai".to_owned())
            .spawn(move || {
                for stream in listener.incoming() {
                    if accepting.stopping.load(Ordering::SeqCst) {
                        break;
                    }
                    let Ok(stream) = stream else { continue };
                    let shared = Arc::clone(&accepting);
                    let _ = std::thread::Builder::new()
                        .name("fake-openai-connection".to_owned())
                        .spawn(move || serve(&shared, stream));
                }
            })
            .expect("the fake OpenAI thread starts");
        Self { shared, port }
    }

    /// `http://127.0.0.1:<port>` — what `RAVEN_TEST_OPENAI_URL` is set to.
    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    /// The next completion answers with this text (replies are given in the order added; a
    /// completion with none left answers with nothing).
    pub fn reply(&self, text: &str) {
        self.shared.state().replies.push_back(text.to_owned());
    }

    /// This key is answered 401 `invalid_api_key`, as OpenAI answers a key it does not know.
    pub fn refuse_key(&self, key: &str) {
        self.shared.state().refused.push(key.to_owned());
    }

    /// This model exists too (only `gpt-6-luna` does at the start); any other is a 404.
    pub fn add_model(&self, model: &str) {
        self.shared.state().models.push(model.to_owned());
    }

    /// The token counts the next completions report.
    pub fn set_usage(&self, input: u64, cached: u64, output: u64) {
        self.shared.state().usage = (input, cached, output);
    }

    /// Every completion answers this status and body from now on (`None`: streams again).
    pub fn fail_completions(&self, failure: Option<(u16, &str)>) {
        self.shared.state().failing = failure.map(|(status, body)| (status, body.to_owned()));
    }

    /// Every key check answers this status and body from now on (`None`: answers again).
    pub fn fail_checks(&self, failure: Option<(u16, &str)>) {
        self.shared.state().failing_checks = failure.map(|(status, body)| (status, body.to_owned()));
    }

    /// Streams end with this event's JSON instead of `response.completed`; `Some(None)` cuts
    /// the stream off with no end event; `None` ends normally again.
    pub fn end_streams_with(&self, ending: Option<Option<&str>>) {
        self.shared.state().ending = ending.map(|event| event.map(str::to_owned));
    }

    /// From now on every request waits, after it is recorded, until [`Self::release`].
    pub fn hold(&self) {
        self.shared.state().held = true;
    }

    pub fn release(&self) {
        self.shared.state().held = false;
        self.shared.released.notify_all();
    }

    /// How many requests are waiting at the gate.
    pub fn waiting(&self) -> usize {
        self.shared.state().waiting
    }

    pub fn calls(&self) -> Vec<OpenAiCall> {
        self.shared.state().calls.clone()
    }

    /// The completions asked for (`POST /v1/responses`), in order.
    pub fn completions(&self) -> Vec<OpenAiCall> {
        self.calls().into_iter().filter(OpenAiCall::is_completion).collect()
    }

    /// The key checks (`GET /v1/models/{id}`), in order.
    pub fn checks(&self) -> Vec<OpenAiCall> {
        self.calls()
            .into_iter()
            .filter(|call| call.method == "GET" && call.path.starts_with("/v1/models/"))
            .collect()
    }

    /// Waits until `ready` holds for the server's state as a test sees it.
    pub fn wait_for(&self, what: &str, ready: impl Fn(&Self) -> bool) {
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        while !ready(self) {
            assert!(std::time::Instant::now() < deadline, "timed out waiting for {what}");
            std::thread::sleep(Duration::from_millis(5));
        }
    }
}

impl Drop for FakeOpenAi {
    fn drop(&mut self) {
        self.shared.stopping.store(true, Ordering::SeqCst);
        self.release();
        // Wake the accept loop so it sees the flag.
        let _ = TcpStream::connect(("127.0.0.1", self.port));
    }
}

fn read_request(stream: &TcpStream) -> Option<OpenAiCall> {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    let mut parts = line.split_whitespace();
    let (method, path) = (parts.next()?.to_owned(), parts.next()?.to_owned());
    let (mut authorization, mut length) = (None, 0usize);
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).ok()? == 0 || header.trim().is_empty() {
            break;
        }
        let Some((name, value)) = header.split_once(':') else { continue };
        match name.trim().to_ascii_lowercase().as_str() {
            "authorization" => authorization = Some(value.trim().to_owned()),
            "content-length" => length = value.trim().parse().ok()?,
            _ => {}
        }
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).ok()?;
    let body = serde_json::from_slice(&body).unwrap_or(Value::Null);
    Some(OpenAiCall { method, path, authorization, body })
}

fn write_json(mut stream: &TcpStream, status: u16, body: &str) {
    let reason = match status {
        200 => "OK",
        401 => "Unauthorized",
        404 => "Not Found",
        429 => "Too Many Requests",
        500 => "Internal Server Error",
        503 => "Service Unavailable",
        _ => "Status",
    };
    let head = format!(
        "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(head.as_bytes()).and_then(|()| stream.write_all(body.as_bytes()));
    let _ = stream.flush();
}

fn error_body(message: &str, kind: &str, code: &str) -> String {
    json!({ "error": { "message": message, "type": kind, "param": null, "code": code } }).to_string()
}

/// One completion as the Responses API streams it: created, the text a few characters at a
/// time, the text done, then `response.completed` with the usage (or the scripted ending).
fn write_stream(
    mut stream: &TcpStream,
    model: &str,
    text: &str,
    usage: (u64, u64, u64),
    ending: Option<Option<String>>,
) {
    let (input, cached, output) = usage;
    let mut events = vec![
        json!({ "type": "response.created", "response": { "id": "resp_fake", "model": model, "status": "in_progress" } }),
        json!({ "type": "response.in_progress", "response": { "id": "resp_fake", "status": "in_progress" } }),
    ];
    let chars: Vec<char> = text.chars().collect();
    for piece in chars.chunks(6) {
        let piece: String = piece.iter().collect();
        events.push(json!({
            "type": "response.output_text.delta",
            "item_id": "msg_fake",
            "output_index": 0,
            "content_index": 0,
            "delta": piece,
        }));
    }
    events.push(json!({ "type": "response.output_text.done", "item_id": "msg_fake", "text": text }));
    match ending {
        None => events.push(json!({
            "type": "response.completed",
            "response": {
                "id": "resp_fake",
                "model": model,
                "status": "completed",
                "usage": {
                    "input_tokens": input,
                    "input_tokens_details": { "cached_tokens": cached },
                    "output_tokens": output,
                    "output_tokens_details": { "reasoning_tokens": 0 },
                    "total_tokens": input + output,
                },
            },
        })),
        Some(Some(event)) => events.push(serde_json::from_str(&event).unwrap_or(Value::Null)),
        Some(None) => {}
    }
    let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n";
    if stream.write_all(head.as_bytes()).is_err() {
        return;
    }
    for (sequence, mut event) in events.into_iter().enumerate() {
        event["sequence_number"] = json!(sequence);
        let name = event["type"].as_str().unwrap_or_default().to_owned();
        let frame = format!("event: {name}\ndata: {event}\n\n");
        if stream.write_all(frame.as_bytes()).and_then(|()| stream.flush()).is_err() {
            return;
        }
    }
}

fn serve(shared: &Shared, stream: TcpStream) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(10)));
    let Some(call) = read_request(&stream) else { return };
    if shared.stopping.load(Ordering::SeqCst) {
        return;
    }
    let mut state = shared.state();
    state.calls.push(call.clone());
    state.waiting += 1;
    while state.held && !shared.stopping.load(Ordering::SeqCst) {
        state = shared.released.wait(state).unwrap_or_else(|poisoned| poisoned.into_inner());
    }
    state.waiting -= 1;
    let refused =
        call.api_key().is_none_or(|key| key.is_empty() || state.refused.iter().any(|bad| bad == key));
    if refused {
        drop(state);
        let message = "Incorrect API key provided. You can find your API key at https://platform.openai.com/account/api-keys.";
        return write_json(&stream, 401, &error_body(message, "invalid_request_error", "invalid_api_key"));
    }
    let unknown = |model: &str| {
        error_body(
            &format!("The model `{model}` does not exist or you do not have access to it."),
            "invalid_request_error",
            "model_not_found",
        )
    };
    match (call.method.as_str(), call.path.as_str()) {
        ("GET", path) if path.starts_with("/v1/models/") => {
            let model = path.trim_start_matches("/v1/models/").to_owned();
            if let Some((status, body)) = state.failing_checks.clone() {
                drop(state);
                return write_json(&stream, status, &body);
            }
            let known = state.models.contains(&model);
            drop(state);
            if known {
                let body =
                    json!({ "id": model, "object": "model", "created": 1_758_000_000, "owned_by": "openai" });
                write_json(&stream, 200, &body.to_string());
            } else {
                write_json(&stream, 404, &unknown(&model));
            }
        }
        ("POST", "/v1/responses") => {
            let model = call.body["model"].as_str().unwrap_or_default().to_owned();
            if let Some((status, body)) = state.failing.clone() {
                drop(state);
                return write_json(&stream, status, &body);
            }
            if !state.models.contains(&model) {
                drop(state);
                return write_json(&stream, 404, &unknown(&model));
            }
            let text = state.replies.pop_front().unwrap_or_default();
            let (usage, ending) = (state.usage, state.ending.clone());
            drop(state);
            write_stream(&stream, &model, &text, usage, ending);
        }
        _ => {
            drop(state);
            write_json(&stream, 404, &error_body("Not found", "invalid_request_error", "unknown_url"));
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A bare HTTP/1.1 request, answered in full.
    fn send(server: &FakeOpenAi, method: &str, path: &str, key: Option<&str>, body: &str) -> String {
        let mut stream = TcpStream::connect(("127.0.0.1", server.port)).expect("connects");
        let key = key.map(|key| format!("Authorization: Bearer {key}\r\n")).unwrap_or_default();
        let request = format!(
            "{method} {path} HTTP/1.1\r\nHost: localhost\r\n{key}Content-Length: {}\r\n\r\n{body}",
            body.len()
        );
        stream.write_all(request.as_bytes()).expect("writes");
        let mut answer = String::new();
        stream.read_to_string(&mut answer).expect("reads");
        answer
    }

    #[test]
    fn it_checks_keys_and_models_and_streams_the_scripted_replies_in_order() {
        let server = FakeOpenAi::start();
        server.refuse_key("sk-bad");
        server.reply("## Heading\n\n- one");

        assert!(
            send(&server, "GET", "/v1/models/gpt-6-luna", Some("sk-good"), "").starts_with("HTTP/1.1 200")
        );
        assert!(
            send(&server, "GET", "/v1/models/gpt-6-luna", Some("sk-bad"), "").starts_with("HTTP/1.1 401")
        );
        assert!(send(&server, "GET", "/v1/models/gpt-6-luna", None, "").starts_with("HTTP/1.1 401"));
        let missing = send(&server, "GET", "/v1/models/gpt-9", Some("sk-good"), "");
        assert!(missing.starts_with("HTTP/1.1 404") && missing.contains("model_not_found"), "{missing}");

        let body = r#"{"model":"gpt-6-luna","instructions":"rules","input":[{"role":"user","content":"the note"}],"stream":true}"#;
        let stream = send(&server, "POST", "/v1/responses", Some("sk-good"), body);
        assert!(stream.contains("text/event-stream"), "{stream}");
        let events: Vec<Value> = stream
            .lines()
            .filter_map(|line| line.strip_prefix("data: "))
            .filter_map(|data| serde_json::from_str::<Value>(data).ok())
            .collect();
        let text: String = events
            .iter()
            .filter(|event| event["type"] == "response.output_text.delta")
            .filter_map(|event| event["delta"].as_str())
            .collect();
        assert_eq!(text, "## Heading\n\n- one");
        let last = events.last().expect("events");
        assert_eq!(last["type"], "response.completed");
        assert_eq!(last["response"]["usage"]["input_tokens"], 1712);
        assert_eq!(last["response"]["usage"]["output_tokens"], 1540);

        let calls = server.completions();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].api_key(), Some("sk-good"));
        assert_eq!(
            (calls[0].instructions(), calls[0].roles(), calls[0].prompt()),
            ("rules", vec!["user".to_owned()], "the note".to_owned())
        );
        assert_eq!(server.checks().len(), 4);
    }

    #[test]
    fn failures_and_endings_can_be_scripted() {
        let server = FakeOpenAi::start();
        server.fail_checks(Some((429, r#"{"error":{"code":"rate_limit_exceeded"}}"#)));
        assert!(send(&server, "GET", "/v1/models/gpt-6-luna", Some("k"), "").starts_with("HTTP/1.1 429"));
        server.fail_completions(Some((503, "")));
        let body = r#"{"model":"gpt-6-luna"}"#;
        assert!(send(&server, "POST", "/v1/responses", Some("k"), body).starts_with("HTTP/1.1 503"));
        server.fail_completions(None);
        server.end_streams_with(Some(Some(r#"{"type":"response.incomplete","response":{}}"#)));
        let cut = send(&server, "POST", "/v1/responses", Some("k"), body);
        assert!(cut.contains("response.incomplete") && !cut.contains("response.completed"), "{cut}");
        let other = send(&server, "POST", "/v1/responses", Some("k"), r#"{"model":"gpt-9"}"#);
        assert!(other.starts_with("HTTP/1.1 404"), "{other}");
    }

    #[test]
    fn a_held_request_waits_for_the_release() {
        let server = Arc::new(FakeOpenAi::start());
        server.hold();
        let asking = Arc::clone(&server);
        let answer = std::thread::spawn(move || send(&asking, "GET", "/v1/models/gpt-6-luna", Some("k"), ""));
        server.wait_for("the request to arrive", |server| server.waiting() == 1);
        assert_eq!(server.checks().len(), 1, "it is recorded before it waits");
        server.release();
        assert!(answer.join().expect("joins").starts_with("HTTP/1.1 200"));
    }
}
