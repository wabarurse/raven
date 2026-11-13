//! The fake Anthropic API: an HTTP server on a loopback port that answers the two routes ✦ refine
//! uses, the way `api.anthropic.com` does — `POST /v1/messages/count_tokens` (the free request
//! that proves a key works) and `POST /v1/messages` (one streamed completion, as server-sent
//! events). It is what `RAVEN_TEST_ANTHROPIC_URL` points at in every test that refines; no test
//! reaches the real API.
//!
//! The knobs are the ones the desktop's `e2e/note-refine.spec.ts` scripts on its model: the
//! replies to give in order, a key that is refused, and a gate that holds every request until
//! the test lets go (`gateLoad` / `__releaseLoad`). Every call is recorded with its `x-api-key`
//! and `anthropic-version` headers and its body.
//!
//! Std only: one thread per connection, `Connection: close` on every answer.

use std::collections::VecDeque;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Condvar, Mutex, MutexGuard};
use std::time::Duration;

use serde_json::{Value, json};

/// One request the server received.
#[derive(Clone, Debug, PartialEq)]
pub struct AnthropicCall {
    pub method: String,
    pub path: String,
    /// The `x-api-key` header, if one was sent.
    pub api_key: Option<String>,
    /// The `anthropic-version` header, if one was sent.
    pub version: Option<String>,
    /// The body as JSON (`null` when it is not).
    pub body: Value,
}

impl AnthropicCall {
    /// A completion (`/v1/messages`), not the key check.
    pub fn is_completion(&self) -> bool {
        self.path == "/v1/messages"
    }

    /// The `system` field: the refine rules.
    pub fn system(&self) -> &str {
        self.body["system"].as_str().unwrap_or_default()
    }

    /// The roles of the turns, in order.
    pub fn roles(&self) -> Vec<String> {
        let turns = self.body["messages"].as_array().cloned().unwrap_or_default();
        turns.iter().map(|turn| turn["role"].as_str().unwrap_or_default().to_owned()).collect()
    }

    /// The last turn's text: the prompt holding the note.
    pub fn prompt(&self) -> String {
        let turns = self.body["messages"].as_array().cloned().unwrap_or_default();
        turns.last().and_then(|turn| turn["content"].as_str()).unwrap_or_default().to_owned()
    }
}

struct State {
    calls: Vec<AnthropicCall>,
    replies: VecDeque<String>,
    refused: Vec<String>,
    held: bool,
    /// Requests waiting at the gate.
    waiting: usize,
    usage: (u64, u64),
    /// An HTTP status every completion answers with instead of a stream.
    failing: Option<(u16, String)>,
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
pub struct FakeAnthropic {
    shared: Arc<Shared>,
    port: u16,
}

impl FakeAnthropic {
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
                held: false,
                waiting: 0,
                usage: (1712, 1540),
                failing: None,
            }),
            released: Condvar::new(),
            stopping: AtomicBool::new(false),
        });
        let accepting = Arc::clone(&shared);
        std::thread::Builder::new()
            .name("fake-anthropic".to_owned())
            .spawn(move || {
                for stream in listener.incoming() {
                    if accepting.stopping.load(Ordering::SeqCst) {
                        break;
                    }
                    let Ok(stream) = stream else { continue };
                    let shared = Arc::clone(&accepting);
                    let _ = std::thread::Builder::new()
                        .name("fake-anthropic-connection".to_owned())
                        .spawn(move || serve(&shared, stream));
                }
            })
            .expect("the fake Anthropic thread starts");
        Self { shared, port }
    }

    /// `http://127.0.0.1:<port>` — what `RAVEN_TEST_ANTHROPIC_URL` is set to.
    pub fn url(&self) -> String {
        format!("http://127.0.0.1:{}", self.port)
    }

    /// The next completion answers with this text (replies are given in the order added; a
    /// completion with none left answers with nothing).
    pub fn reply(&self, text: &str) {
        self.shared.state().replies.push_back(text.to_owned());
    }

    /// This key is answered 401, as Anthropic answers a key it does not know.
    pub fn refuse_key(&self, key: &str) {
        self.shared.state().refused.push(key.to_owned());
    }

    /// The token counts the next completions report.
    pub fn set_usage(&self, input: u64, output: u64) {
        self.shared.state().usage = (input, output);
    }

    /// Every completion answers this status and body from now on (`None`: streams again).
    pub fn fail_completions(&self, failure: Option<(u16, &str)>) {
        self.shared.state().failing = failure.map(|(status, body)| (status, body.to_owned()));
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

    pub fn calls(&self) -> Vec<AnthropicCall> {
        self.shared.state().calls.clone()
    }

    /// The completions asked for (`/v1/messages`), in order.
    pub fn completions(&self) -> Vec<AnthropicCall> {
        self.calls().into_iter().filter(AnthropicCall::is_completion).collect()
    }

    /// The key checks (`/v1/messages/count_tokens`), in order.
    pub fn checks(&self) -> Vec<AnthropicCall> {
        self.calls().into_iter().filter(|call| call.path == "/v1/messages/count_tokens").collect()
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

impl Drop for FakeAnthropic {
    fn drop(&mut self) {
        self.shared.stopping.store(true, Ordering::SeqCst);
        self.release();
        // Wake the accept loop so it sees the flag.
        let _ = TcpStream::connect(("127.0.0.1", self.port));
    }
}

fn read_request(stream: &TcpStream) -> Option<AnthropicCall> {
    let mut reader = BufReader::new(stream);
    let mut line = String::new();
    reader.read_line(&mut line).ok()?;
    let mut parts = line.split_whitespace();
    let (method, path) = (parts.next()?.to_owned(), parts.next()?.to_owned());
    let (mut api_key, mut version, mut length) = (None, None, 0usize);
    loop {
        let mut header = String::new();
        if reader.read_line(&mut header).ok()? == 0 || header.trim().is_empty() {
            break;
        }
        let Some((name, value)) = header.split_once(':') else { continue };
        match name.trim().to_ascii_lowercase().as_str() {
            "x-api-key" => api_key = Some(value.trim().to_owned()),
            "anthropic-version" => version = Some(value.trim().to_owned()),
            "content-length" => length = value.trim().parse().ok()?,
            _ => {}
        }
    }
    let mut body = vec![0u8; length];
    reader.read_exact(&mut body).ok()?;
    let body = serde_json::from_slice(&body).unwrap_or(Value::Null);
    Some(AnthropicCall { method, path, api_key, version, body })
}

fn write_json(mut stream: &TcpStream, status: u16, body: &str) {
    let reason = match status {
        200 => "OK",
        401 => "Unauthorized",
        404 => "Not Found",
        429 => "Too Many Requests",
        _ => "Status",
    };
    let head = format!(
        "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(head.as_bytes()).and_then(|()| stream.write_all(body.as_bytes()));
    let _ = stream.flush();
}

/// One completion as Anthropic streams it: the prompt's size, the text a few characters at a
/// time, the reply's size, the end.
fn write_stream(mut stream: &TcpStream, text: &str, (input, output): (u64, u64)) {
    let mut events = vec![
        json!({ "type": "message_start", "message": { "usage": { "input_tokens": input } } }),
        json!({ "type": "content_block_start", "index": 0, "content_block": { "type": "text", "text": "" } }),
    ];
    let chars: Vec<char> = text.chars().collect();
    for piece in chars.chunks(6) {
        let piece: String = piece.iter().collect();
        events.push(json!({
            "type": "content_block_delta",
            "index": 0,
            "delta": { "type": "text_delta", "text": piece },
        }));
    }
    events.push(json!({ "type": "content_block_stop", "index": 0 }));
    events.push(json!({
        "type": "message_delta",
        "delta": { "stop_reason": "end_turn" },
        "usage": { "output_tokens": output },
    }));
    events.push(json!({ "type": "message_stop" }));
    let head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n";
    if stream.write_all(head.as_bytes()).is_err() {
        return;
    }
    for event in events {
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
    let refused = call.api_key.as_ref().is_none_or(|key| key.is_empty() || state.refused.contains(key));
    if call.method != "POST" {
        drop(state);
        return write_json(
            &stream,
            404,
            r#"{"type":"error","error":{"type":"not_found_error","message":"not found"}}"#,
        );
    }
    if refused {
        drop(state);
        return write_json(
            &stream,
            401,
            r#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#,
        );
    }
    match call.path.as_str() {
        "/v1/messages/count_tokens" => {
            drop(state);
            write_json(&stream, 200, r#"{"input_tokens":8}"#);
        }
        "/v1/messages" => {
            if let Some((status, body)) = state.failing.clone() {
                drop(state);
                return write_json(&stream, status, &body);
            }
            let text = state.replies.pop_front().unwrap_or_default();
            let usage = state.usage;
            drop(state);
            write_stream(&stream, &text, usage);
        }
        _ => {
            drop(state);
            write_json(
                &stream,
                404,
                r#"{"type":"error","error":{"type":"not_found_error","message":"not found"}}"#,
            );
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A bare HTTP/1.1 request, answered in full.
    fn post(server: &FakeAnthropic, path: &str, key: Option<&str>, body: &str) -> String {
        let mut stream = TcpStream::connect(("127.0.0.1", server.port)).expect("connects");
        let key = key.map(|key| format!("x-api-key: {key}\r\n")).unwrap_or_default();
        let request = format!(
            "POST {path} HTTP/1.1\r\nHost: localhost\r\n{key}anthropic-version: 2023-06-01\r\nContent-Length: {}\r\n\r\n{body}",
            body.len()
        );
        stream.write_all(request.as_bytes()).expect("writes");
        let mut answer = String::new();
        stream.read_to_string(&mut answer).expect("reads");
        answer
    }

    #[test]
    fn it_checks_keys_and_streams_the_scripted_replies_in_order() {
        let server = FakeAnthropic::start();
        server.refuse_key("sk-ant-bad");
        server.reply("## Heading\n\n- one");

        assert!(
            post(&server, "/v1/messages/count_tokens", Some("sk-ant-good"), "{}").starts_with("HTTP/1.1 200")
        );
        assert!(
            post(&server, "/v1/messages/count_tokens", Some("sk-ant-bad"), "{}").starts_with("HTTP/1.1 401")
        );
        assert!(post(&server, "/v1/messages/count_tokens", None, "{}").starts_with("HTTP/1.1 401"));

        let body = r#"{"system":"rules","messages":[{"role":"user","content":"the note"}]}"#;
        let stream = post(&server, "/v1/messages", Some("sk-ant-good"), body);
        assert!(stream.contains("text/event-stream"), "{stream}");
        let text: String = stream
            .lines()
            .filter_map(|line| line.strip_prefix("data: "))
            .filter_map(|data| serde_json::from_str::<Value>(data).ok())
            .filter_map(|event| event["delta"]["text"].as_str().map(str::to_owned))
            .collect();
        assert_eq!(text, "## Heading\n\n- one");
        assert!(stream.contains(r#""input_tokens":1712"#) && stream.contains(r#""output_tokens":1540"#));

        let calls = server.completions();
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].api_key.as_deref(), Some("sk-ant-good"));
        assert_eq!(calls[0].version.as_deref(), Some("2023-06-01"));
        assert_eq!(
            (calls[0].system(), calls[0].roles(), calls[0].prompt()),
            ("rules", vec!["user".to_owned()], "the note".to_owned())
        );
        assert_eq!(server.checks().len(), 3);
    }

    #[test]
    fn a_held_request_waits_for_the_release() {
        let server = Arc::new(FakeAnthropic::start());
        server.hold();
        let asking = Arc::clone(&server);
        let answer = std::thread::spawn(move || post(&asking, "/v1/messages/count_tokens", Some("k"), "{}"));
        server.wait_for("the request to arrive", |server| server.waiting() == 1);
        assert_eq!(server.checks().len(), 1, "it is recorded before it waits");
        server.release();
        assert!(answer.join().expect("joins").starts_with("HTTP/1.1 200"));
    }
}
