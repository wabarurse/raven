//! ✦ Refine over Claude: the Anthropic call behind `raven_core::refine`.
//!
//! Two sources, both copied and both held to their originals by the drift tests below:
//! - [`wire`]: `desktop/src-tauri/src/refine.rs` — constants, error sentences, the
//!   server-sent-events decoder, the usage line. Byte for byte.
//! - the request body, the model and its name: `desktop/src/lib/claudeRefine.ts`.
//!
//! The call itself goes through [`HttpClient`] like every other request of the app, so the
//! loopback guard decides whether it may leave the machine. The key is handed in as a
//! [`Secret`] for the one request that needs it; nothing here stores, logs or returns it.

#[rustfmt::skip]
mod wire;

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use raven_core::refine::{ChatMessage, Role};
use raven_store::Secret;
use serde_json::{Value, json};

pub use wire::{
    API_BASE, API_VERSION, CHECK_MODEL, Event, KEY_FILE, SseData, api_error, parse_event, usage_line,
};

use crate::guard::HttpClient;
use crate::server::is_loopback_url;
use crate::{Method, NetError};

/// `CLAUDE_MODEL_ID` of `claudeRefine.ts`.
pub const MODEL_ID: &str = "claude-haiku-5-5";
/// `CLAUDE_MODEL_NAME`: what the status strip and settings call the model.
pub const MODEL_NAME: &str = "claude haiku 5.5";
/// `CLAUDE_MAX_TOKENS`: room for the longest chunk to come back in full.
pub const MAX_TOKENS: u32 = 16_000;

/// What a refine says when no key is saved (`refine_complete` / `refine_check_key`).
pub const NO_KEY: &str = "add your anthropic api key in settings → refine.";
/// The progress text while the key is checked (`claudeRefineModel.load`).
pub const CHECKING_KEY: &str = "checking your api key…";
/// What a cancelled completion comes back as (`stream` in `refine.rs`).
pub const CANCELLED: &str = "cancelled";

/// `RAVEN_TEST_ANTHROPIC_URL`: a loopback server that stands in for Anthropic. Every test that
/// refines sets it; setting it also turns the loopback guard on (see `NetConfig::from_env`).
pub const TEST_URL_ENV: &str = "RAVEN_TEST_ANTHROPIC_URL";
/// `ANTHROPIC_API_KEY`: a key from the environment wins for that run and is never written.
pub const KEY_ENV: &str = "ANTHROPIC_API_KEY";

/// How often a waiting stream looks at its cancel flag.
const CANCEL_POLL: Duration = Duration::from_millis(50);
/// The key check is one small request; a server that does not answer it is unreachable.
const CHECK_TIMEOUT: Duration = Duration::from_secs(20);
/// A stream that sends nothing for this long has dropped.
const STREAM_IDLE: Duration = Duration::from_secs(120);

/// Where Anthropic is for this run: the test server when one is given **and** it is loopback,
/// otherwise the real API. A test URL that is not loopback is ignored — with the guard on, the
/// real API is then refused, so a mistyped test URL can never send a note anywhere.
pub fn api_base(test_url: Option<&str>) -> String {
    match test_url.map(str::trim).filter(|url| !url.is_empty()) {
        Some(url) if is_loopback_url(url) => url.trim_end_matches('/').to_owned(),
        _ => API_BASE.to_owned(),
    }
}

/// `requestBody` of `claudeRefine.ts`: the Messages API body for one completion. The system
/// message (the refine rules) goes in `system`; the rest are the turns. Effort stays low, and
/// there is no `temperature` — Haiku 5.5 rejects any value but the default.
pub fn request_body(messages: &[ChatMessage]) -> Value {
    let system: Vec<&str> = messages
        .iter()
        .filter(|message| message.role == Role::System)
        .map(|message| message.content.as_str())
        .collect();
    let system = system.join("\n\n");
    let turns: Vec<Value> = messages
        .iter()
        .filter(|message| message.role != Role::System)
        .map(|message| json!({ "role": message.role, "content": message.content }))
        .collect();
    let mut body = json!({ "model": MODEL_ID, "max_tokens": MAX_TOKENS, "stream": true });
    let fields = body.as_object_mut().expect("an object");
    if !system.is_empty() {
        fields.insert("system".to_owned(), json!(system));
    }
    fields.insert("messages".to_owned(), json!(turns));
    fields.insert("output_config".to_owned(), json!({ "effort": "low" }));
    body
}

/// The size of one completion, for the usage line.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Usage {
    pub input: u64,
    pub output: u64,
}

impl Usage {
    pub fn add(&mut self, other: Usage) {
        self.input += other.input;
        self.output += other.output;
    }

    /// The desktop's log line (`usage_line`), which this app shows instead of logging.
    pub fn line(&self) -> String {
        usage_line(MODEL_ID, self.input, self.output)
    }

    /// The same line as a status bar has room for it: without the log tag and the price list
    /// (`claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009`).
    pub fn short(&self) -> String {
        let line = self.line();
        let line = line.strip_prefix("[refine] ").unwrap_or(&line);
        line.split(" (at ").next().unwrap_or(line).to_owned()
    }
}

/// One finished completion.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Completion {
    pub text: String,
    pub usage: Usage,
}

/// The Anthropic client. Cheap to clone: it shares the app's connection pool and guard record.
#[derive(Clone, Debug)]
pub struct Anthropic {
    http: HttpClient,
    api_base: String,
}

impl Anthropic {
    pub fn new(http: HttpClient, api_base: &str) -> Self {
        Self { http, api_base: api_base.trim_end_matches('/').to_owned() }
    }

    pub fn api_base(&self) -> &str {
        &self.api_base
    }

    /// The desktop's `request`: the three headers and the body. The guard's refusal reads like
    /// any other failure to connect.
    fn request(&self, path: &str, key: &Secret, body: &Value) -> Result<reqwest::RequestBuilder, String> {
        let url = format!("{}{path}", self.api_base);
        let request = self.http.request(Method::POST, &url).map_err(|error| match error {
            NetError::NotLoopback(_) => format!("could not reach anthropic: {error}"),
            other => format!("could not reach anthropic: {other}"),
        })?;
        Ok(request
            .header("x-api-key", key.expose())
            .header("anthropic-version", API_VERSION)
            .header("content-type", "application/json")
            .body(body.to_string()))
    }

    /// `refine_check_key`: proves the key works without spending anything, by counting the
    /// tokens of a one-word message.
    pub async fn check_key(&self, key: &Secret) -> Result<(), String> {
        if key.is_empty() {
            return Err(NO_KEY.to_owned());
        }
        let body = json!({ "model": CHECK_MODEL, "messages": [{ "role": "user", "content": "hi" }] });
        let response = self
            .request("/v1/messages/count_tokens", key, &body)?
            .timeout(CHECK_TIMEOUT)
            .send()
            .await
            .map_err(|error| format!("could not reach anthropic: {}", plain(&error)))?;
        let status = response.status().as_u16();
        if response.status().is_success() {
            return Ok(());
        }
        let text = response.text().await.unwrap_or_default();
        Err(api_error(status, &text))
    }

    /// `refine_complete`: one streamed completion. `body` is the Messages API request (with
    /// `stream: true`); every text delta goes to `on_delta`, the whole reply comes back at the
    /// end. Setting `cancelled` ends it with [`CANCELLED`] within [`CANCEL_POLL`].
    pub async fn complete(
        &self,
        key: &Secret,
        body: &Value,
        on_delta: &mut dyn FnMut(&str),
        cancelled: &AtomicBool,
    ) -> Result<Completion, String> {
        if key.is_empty() {
            return Err(NO_KEY.to_owned());
        }
        let stopped = || cancelled.load(Ordering::Relaxed);
        let send = self.request("/v1/messages", key, body)?.send();
        tokio::pin!(send);
        let mut response = loop {
            if stopped() {
                return Err(CANCELLED.to_owned());
            }
            match tokio::time::timeout(CANCEL_POLL, &mut send).await {
                Ok(response) => {
                    break response
                        .map_err(|error| format!("could not reach anthropic: {}", plain(&error)))?;
                }
                Err(_) => continue,
            }
        };
        let status = response.status().as_u16();
        if !response.status().is_success() {
            let text = response.text().await.unwrap_or_default();
            return Err(api_error(status, &text));
        }
        let mut lines = SseData::default();
        let mut reply = String::new();
        let mut usage = Usage::default();
        let mut idle = Duration::ZERO;
        loop {
            if stopped() {
                return Err(CANCELLED.to_owned());
            }
            let chunk = match tokio::time::timeout(CANCEL_POLL, response.chunk()).await {
                Ok(chunk) => chunk
                    .map_err(|error| format!("the connection to anthropic dropped: {}", plain(&error)))?,
                Err(_) => {
                    idle += CANCEL_POLL;
                    if idle >= STREAM_IDLE {
                        return Err("the connection to anthropic dropped: nothing arrived.".to_owned());
                    }
                    continue;
                }
            };
            idle = Duration::ZERO;
            let Some(chunk) = chunk else { break };
            for data in lines.push(&chunk) {
                match parse_event(&data)? {
                    Event::Text(text) => {
                        reply.push_str(&text);
                        on_delta(&text);
                    }
                    Event::Input(n) => usage.input = n,
                    Event::Output(n) => usage.output = n,
                    Event::Nothing => {}
                }
            }
        }
        Ok(Completion { text: reply, usage })
    }
}

/// A transport error without its URL: the sentence is shown on screen, and a URL adds nothing
/// a person can act on.
fn plain(error: &reqwest::Error) -> String {
    let mut text = error.to_string();
    let mut source = std::error::Error::source(error);
    while let Some(cause) = source {
        text = cause.to_string();
        source = cause.source();
    }
    text
}

#[cfg(test)]
mod tests {
    use std::io::{Read, Write};
    use std::net::TcpListener;
    use std::sync::mpsc;

    use raven_core::refine::refine_messages;

    use super::*;
    use crate::Policy;

    const DESKTOP: &str = include_str!("../../../../../desktop/src-tauri/src/refine.rs");
    const CLAUDE: &str = include_str!("../../../../../desktop/src/lib/claudeRefine.ts");
    const WIRE: &str = include_str!("wire.rs");

    /// Every block of `wire.rs` between a `copied` and an `end` marker.
    fn copied_blocks() -> Vec<(&'static str, &'static str)> {
        let mut blocks = Vec::new();
        let mut rest = WIRE;
        while let Some(at) = rest.find("// --- copied: ") {
            let after = &rest[at + "// --- copied: ".len()..];
            let (name, body) = after.split_once(" ---\n").expect("a marker line");
            let (block, tail) = body.split_once("// --- end ---\n").expect("an end marker");
            blocks.push((name, block));
            rest = tail;
        }
        blocks
    }

    #[test]
    fn the_copy_is_the_desktops_refine_rs_byte_for_byte() {
        let blocks = copied_blocks();
        assert_eq!(
            blocks.iter().map(|(name, _)| *name).collect::<Vec<_>>(),
            ["constants", "wire", "tests"],
            "wire.rs lost a block"
        );
        for (name, block) in blocks {
            assert!(block.len() > 200, "the {name} block is empty");
            assert!(
                DESKTOP.contains(block),
                "the {name} block of raven-net/src/refine/wire.rs is no longer in \
                 desktop/src-tauri/src/refine.rs — the desktop changed; copy it again"
            );
        }
        // Nothing but the copies, their markers and the module's opening is in the file.
        let own: usize = copied_blocks().iter().map(|(_, block)| block.len()).sum();
        assert!(WIRE.len() - own < 1_100, "wire.rs holds code of its own; it must only hold copies");
    }

    #[test]
    fn the_constants_are_the_desktops() {
        assert_eq!(API_BASE, "https://api.anthropic.com");
        for line in [
            format!("pub const API_BASE: &str = \"{API_BASE}\";"),
            format!("pub const API_VERSION: &str = \"{API_VERSION}\";"),
            format!("pub const KEY_FILE: &str = \"{KEY_FILE}\";"),
            format!("pub const CHECK_MODEL: &str = \"{CHECK_MODEL}\";"),
            "const PRICE_IN: f64 = 0.10;".to_owned(),
            "const PRICE_OUT: f64 = 0.50;".to_owned(),
            format!("ok_or(\"{NO_KEY}\")"),
            format!("return Err(\"{CANCELLED}\".into());"),
        ] {
            assert!(DESKTOP.contains(&line), "desktop/src-tauri/src/refine.rs no longer has `{line}`");
        }
        for line in [
            format!("export const CLAUDE_MODEL_ID = '{MODEL_ID}'"),
            format!("export const CLAUDE_MODEL_NAME = '{MODEL_NAME}'"),
            "export const CLAUDE_MAX_TOKENS = 16_000".to_owned(),
            format!("onProgress({{ progress: 0, text: '{CHECKING_KEY}' }})"),
            // The shape of the body, field by field and in this order.
            "    model: CLAUDE_MODEL_ID,\n    max_tokens: CLAUDE_MAX_TOKENS,\n    stream: true,\n    \
             ...(system ? { system } : {}),\n    messages: messages.filter((m) => m.role !== 'system')\
             .map(({ role, content }) => ({ role, content })),\n    output_config: { effort: 'low' },\n"
                .to_owned(),
            "const system = messages.filter((m) => m.role === 'system').map((m) => m.content).join('\\n\\n')"
                .to_owned(),
        ] {
            assert!(CLAUDE.contains(&line), "desktop/src/lib/claudeRefine.ts no longer has `{line}`");
        }
        assert_eq!(MAX_TOKENS, 16_000);
    }

    #[test]
    fn the_body_is_the_desktops_request_body() {
        let messages = refine_messages("met w/ sam", 1, 1, false);
        let body = request_body(&messages);
        let keys: Vec<&str> = body.as_object().expect("object").keys().map(String::as_str).collect();
        assert_eq!(keys, ["model", "max_tokens", "stream", "system", "messages", "output_config"]);
        assert_eq!(body["model"], MODEL_ID);
        assert_eq!(body["max_tokens"], 16_000);
        assert_eq!(body["stream"], true);
        assert_eq!(body["system"], messages[0].content);
        assert_eq!(body["messages"], json!([{ "role": "user", "content": messages[1].content }]));
        assert_eq!(body["output_config"], json!({ "effort": "low" }));
        assert!(body.get("temperature").is_none());

        let turns_only = request_body(&messages[1..]);
        assert!(turns_only.get("system").is_none(), "no system message, no system field");
    }

    #[test]
    fn a_test_server_must_be_loopback_or_it_is_ignored() {
        assert_eq!(api_base(None), API_BASE);
        assert_eq!(api_base(Some("  ")), API_BASE);
        assert_eq!(api_base(Some("http://127.0.0.1:4010/")), "http://127.0.0.1:4010");
        assert_eq!(api_base(Some("http://localhost:4010")), "http://localhost:4010");
        for elsewhere in ["https://example.com", "http://localhost.example.com", "http://10.0.0.2:4010"] {
            assert_eq!(api_base(Some(elsewhere)), API_BASE, "{elsewhere}");
        }
    }

    fn runtime() -> tokio::runtime::Runtime {
        tokio::runtime::Builder::new_current_thread().enable_all().build().expect("runtime")
    }

    /// A loopback server that answers one request with `response` and hands back what it was sent.
    fn serve_once(response: String) -> (String, mpsc::Receiver<String>) {
        let listener = TcpListener::bind("127.0.0.1:0").expect("binds");
        let origin = format!("http://{}", listener.local_addr().expect("address"));
        let (seen, requests) = mpsc::channel();
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut request = Vec::new();
                let mut buffer = [0u8; 4096];
                // Headers, then as many body bytes as Content-Length says.
                while let Ok(n) = stream.read(&mut buffer) {
                    if n == 0 {
                        break;
                    }
                    request.extend_from_slice(&buffer[..n]);
                    let text = String::from_utf8_lossy(&request);
                    if let Some((head, body)) = text.split_once("\r\n\r\n") {
                        let length = head
                            .lines()
                            .find_map(|line| {
                                line.to_ascii_lowercase()
                                    .strip_prefix("content-length:")?
                                    .trim()
                                    .parse::<usize>()
                                    .ok()
                            })
                            .unwrap_or(0);
                        if body.len() >= length {
                            break;
                        }
                    }
                }
                let _ = seen.send(String::from_utf8_lossy(&request).into_owned());
                let _ = stream.write_all(response.as_bytes());
            }
        });
        (origin, requests)
    }

    fn sse(events: &[&str]) -> String {
        let body: String = events.iter().map(|event| format!("event: x\ndata: {event}\n\n")).collect();
        format!("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n{body}")
    }

    #[test]
    fn the_real_api_is_refused_under_the_guard_before_any_socket() {
        let http = HttpClient::new(Policy::LoopbackOnly).expect("client");
        let anthropic = Anthropic::new(http.clone(), &api_base(None));
        let key = Secret::new("sk-ant-never-sent");
        let cancelled = AtomicBool::new(false);
        let (check, complete) = runtime().block_on(async {
            let body = request_body(&refine_messages("text", 1, 1, false));
            (anthropic.check_key(&key).await, anthropic.complete(&key, &body, &mut |_| {}, &cancelled).await)
        });
        for error in [check.expect_err("refused"), complete.expect_err("refused")] {
            assert!(
                error.starts_with(
                    "could not reach anthropic: blocked a request to https://api.anthropic.com/"
                ),
                "{error}"
            );
            assert!(!error.contains("sk-ant"), "{error}");
        }
        assert_eq!(http.requests(), 0, "nothing was sent");
        assert_eq!(
            http.blocked(),
            ["https://api.anthropic.com/v1/messages/count_tokens", "https://api.anthropic.com/v1/messages"]
        );
    }

    #[test]
    fn a_completion_streams_its_deltas_and_counts_its_tokens() {
        let (origin, requests) = serve_once(sse(&[
            r#"{"type":"message_start","message":{"usage":{"input_tokens":1700,"cache_read_input_tokens":12}}}"#,
            r###"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"## Pl"}}"###,
            r#"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hm"}}"#,
            r#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"an"}}"#,
            r#"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1540}}"#,
            r#"{"type":"message_stop"}"#,
        ]));
        let anthropic = Anthropic::new(HttpClient::new(Policy::LoopbackOnly).expect("client"), &origin);
        let body = request_body(&refine_messages("plan", 1, 1, false));
        let mut deltas = Vec::new();
        let cancelled = AtomicBool::new(false);
        let done = runtime()
            .block_on(anthropic.complete(
                &Secret::new("sk-ant-test"),
                &body,
                &mut |delta| deltas.push(delta.to_owned()),
                &cancelled,
            ))
            .expect("completes");
        assert_eq!(deltas, ["## Pl", "an"]);
        assert_eq!(done.text, "## Plan");
        assert_eq!(done.usage, Usage { input: 1712, output: 1540 });
        assert_eq!(
            done.usage.line(),
            "[refine] claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009 (at $0.1/$0.5 per MTok)"
        );
        assert_eq!(done.usage.short(), "claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009");

        let request = requests.recv().expect("the request").to_ascii_lowercase();
        assert!(request.starts_with("post /v1/messages http/1.1"), "{request}");
        assert!(request.contains("x-api-key: sk-ant-test"), "{request}");
        assert!(request.contains("anthropic-version: 2023-06-01"), "{request}");
        assert!(request.contains("content-type: application/json"), "{request}");
        assert!(request.contains(r#""stream":true"#), "{request}");
    }

    #[test]
    fn errors_are_the_desktops_sentences() {
        let answer = |status: &str, body: &str| {
            format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
        };
        let key = Secret::new("sk-ant-test");
        let body = request_body(&refine_messages("plan", 1, 1, false));
        let cancelled = AtomicBool::new(false);
        let client =
            |origin: &str| Anthropic::new(HttpClient::new(Policy::LoopbackOnly).expect("client"), origin);

        let (origin, requests) = serve_once(answer(
            "401 Unauthorized",
            r#"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#,
        ));
        let refused = runtime().block_on(client(&origin).check_key(&key)).expect_err("refused");
        assert_eq!(refused, "anthropic did not accept that api key.");
        let request = requests.recv().expect("the request");
        assert!(request.starts_with("POST /v1/messages/count_tokens HTTP/1.1"), "{request}");
        assert!(
            request.ends_with(r#"{"model":"claude-haiku-5-5","messages":[{"role":"user","content":"hi"}]}"#),
            "{request}"
        );

        let (origin, _requests) = serve_once(answer("200 OK", r#"{"input_tokens":8}"#));
        runtime().block_on(client(&origin).check_key(&key)).expect("accepted");

        let (origin, _requests) = serve_once(answer("429 Too Many Requests", ""));
        let limited = runtime()
            .block_on(client(&origin).complete(&key, &body, &mut |_| {}, &cancelled))
            .expect_err("limited");
        assert_eq!(limited, "anthropic's rate limit was hit — try again in a moment.");

        let (origin, _requests) = serve_once(sse(&[
            r#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"half"}}"#,
            r#"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"#,
        ]));
        let declined = runtime()
            .block_on(client(&origin).complete(&key, &body, &mut |_| {}, &cancelled))
            .expect_err("declined");
        assert_eq!(declined, "claude declined to rewrite this note.");

        // Nothing listens here: the sentence names anthropic, not the address or the key.
        let unreachable = runtime().block_on(client("http://127.0.0.1:9").check_key(&key)).expect_err("down");
        assert!(unreachable.starts_with("could not reach anthropic: "), "{unreachable}");
        assert!(!unreachable.contains("sk-ant") && !unreachable.contains("127.0.0.1"), "{unreachable}");

        // No key, no request.
        let none = runtime().block_on(client(&origin).check_key(&Secret::default())).expect_err("no key");
        assert_eq!(none, NO_KEY);
    }

    #[test]
    fn a_cancelled_completion_stops_without_waiting_for_the_stream() {
        // The server sends one delta and then holds the stream open.
        let listener = TcpListener::bind("127.0.0.1:0").expect("binds");
        let origin = format!("http://{}", listener.local_addr().expect("address"));
        let (release, held) = mpsc::channel::<()>();
        std::thread::spawn(move || {
            if let Ok((mut stream, _)) = listener.accept() {
                let mut buffer = [0u8; 8192];
                let _ = stream.read(&mut buffer);
                let _ = stream.write_all(
                    sse(&[r#"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"one"}}"#])
                        .as_bytes(),
                );
                let _ = stream.flush();
                let _ = held.recv_timeout(Duration::from_secs(20));
            }
        });
        let anthropic = Anthropic::new(HttpClient::new(Policy::LoopbackOnly).expect("client"), &origin);
        let body = request_body(&refine_messages("plan", 1, 1, false));
        let cancelled = AtomicBool::new(false);
        let began = std::time::Instant::now();
        let result = runtime().block_on(anthropic.complete(
            &Secret::new("sk-ant-test"),
            &body,
            &mut |_| cancelled.store(true, Ordering::Relaxed),
            &cancelled,
        ));
        assert_eq!(result, Err(CANCELLED.to_owned()));
        assert!(began.elapsed() < Duration::from_secs(5), "took {:?}", began.elapsed());
        drop(release);
    }
}
