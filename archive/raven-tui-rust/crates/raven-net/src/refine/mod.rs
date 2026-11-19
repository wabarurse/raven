//! ✦ Refine over OpenAI (v2 plan §5): the Responses API call behind `raven_core::refine`.
//!
//! One completion is `POST {base}/v1/responses` with `stream: true`; the key is proved once a
//! session with `GET {base}/v1/models/{model}`, which costs nothing. [`wire`] decodes the stream,
//! turns error bodies into sentences and prices the answer.
//!
//! The call goes through [`HttpClient`] like every other request of the app, so the loopback
//! guard decides whether it may leave the machine. The key is handed in as a [`Secret`] for the
//! one request that needs it, as `Authorization: Bearer`; nothing here stores, logs or returns it.

mod wire;

use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use raven_core::refine::{ChatMessage, Role};
use raven_store::Secret;
use serde_json::{Value, json};

pub use wire::{
    CUT_SHORT, DECLINED, Event, LONG_PROMPT, OUT_OF_CREDIT, PRICED_MODEL, RATE_LIMITED, REJECTED_KEY,
    SseData, Tokens, UNAVAILABLE, UNFINISHED, api_error, cannot_use, cost_nanos, grouped, parse_event,
    usage_line,
};

use crate::guard::HttpClient;
use crate::server::is_loopback_url;
use crate::{Method, NetError};

/// OpenAI's API.
pub const API_BASE: &str = "https://api.openai.com";
/// D1 of the v2 plan: the model a fresh settings.toml names (`[refine] model`).
pub const MODEL_ID: &str = "gpt-6-luna";
/// `[refine] effort` of a fresh settings.toml.
pub const DEFAULT_EFFORT: &str = "low";
/// Room for the longest chunk (30 000 characters) to come back in full.
pub const MAX_OUTPUT_TOKENS: u32 = 16_000;

/// What a refine says when no key is set (in settings.toml or `OPENAI_API_KEY`).
pub const NO_KEY: &str = "add openai_api_key to ~/.raven/settings.toml (:settings).";
/// The progress text while the key is checked.
pub const CHECKING_KEY: &str = "checking your api key…";
/// What a cancelled completion comes back as.
pub const CANCELLED: &str = "cancelled";

/// `RAVEN_TEST_OPENAI_URL`: a loopback server that stands in for OpenAI. Every test that
/// refines sets it; setting it also turns the loopback guard on (see `NetConfig::from_env`).
pub const TEST_URL_ENV: &str = "RAVEN_TEST_OPENAI_URL";
/// `OPENAI_API_KEY`: a key from the environment wins for that run and is never written.
pub const KEY_ENV: &str = "OPENAI_API_KEY";

/// How often a waiting stream looks at its cancel flag.
const CANCEL_POLL: Duration = Duration::from_millis(50);
/// The key check is one small request; a server that does not answer it is unreachable.
const CHECK_TIMEOUT: Duration = Duration::from_secs(20);
/// A stream that sends nothing for this long has dropped.
const STREAM_IDLE: Duration = Duration::from_secs(120);

/// Where OpenAI is for this run: the test server when one is given **and** it is loopback,
/// otherwise the real API. A test URL that is not loopback is ignored — with the guard on, the
/// real API is then refused, so a mistyped test URL can never send a note anywhere.
pub fn api_base(test_url: Option<&str>) -> String {
    match test_url.map(str::trim).filter(|url| !url.is_empty()) {
        Some(url) if is_loopback_url(url) => url.trim_end_matches('/').to_owned(),
        _ => API_BASE.to_owned(),
    }
}

/// The Responses API body for one completion. The system messages (the refine rules) become
/// `instructions`; the other turns are `input`. `store: false` so OpenAI keeps no copy of the
/// note; no `temperature` (reasoning models take only the default).
pub fn request_body(messages: &[ChatMessage], model: &str, effort: &str) -> Value {
    let system: Vec<&str> = messages
        .iter()
        .filter(|message| message.role == Role::System)
        .map(|message| message.content.as_str())
        .collect();
    let instructions = system.join("\n\n");
    let turns: Vec<Value> = messages
        .iter()
        .filter(|message| message.role != Role::System)
        .map(|message| json!({ "role": message.role, "content": message.content }))
        .collect();
    let mut body = json!({ "model": model });
    let fields = body.as_object_mut().expect("an object");
    if !instructions.is_empty() {
        fields.insert("instructions".to_owned(), json!(instructions));
    }
    fields.insert("input".to_owned(), json!(turns));
    fields.insert("reasoning".to_owned(), json!({ "effort": effort }));
    fields.insert("max_output_tokens".to_owned(), json!(MAX_OUTPUT_TOKENS));
    fields.insert("store".to_owned(), json!(false));
    fields.insert("stream".to_owned(), json!(true));
    body
}

/// What a refine cost: the tokens of all its responses and their price (each response priced
/// on its own, as OpenAI bills them). `nanos` is `None` when the model's price is not known.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Usage {
    pub model: String,
    pub tokens: Tokens,
    pub nanos: Option<u64>,
    pub responses: u32,
}

impl Usage {
    pub fn add(&mut self, model: &str, tokens: Tokens) {
        let cost = cost_nanos(model, tokens);
        self.nanos = match (self.responses, self.nanos, cost) {
            (0, _, cost) => cost,
            (_, Some(sum), Some(cost)) => Some(sum + cost),
            _ => None,
        };
        model.clone_into(&mut self.model);
        self.tokens.input += tokens.input;
        self.tokens.cached += tokens.cached;
        self.tokens.output += tokens.output;
        self.responses += 1;
    }

    /// `gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016` — on the refine bar.
    pub fn line(&self) -> String {
        usage_line(&self.model, self.tokens, self.nanos)
    }
}

/// One finished completion.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Completion {
    pub text: String,
    pub tokens: Tokens,
}

/// The OpenAI client. Cheap to clone: it shares the app's connection pool and guard record.
#[derive(Clone, Debug)]
pub struct OpenAi {
    http: HttpClient,
    api_base: String,
}

impl OpenAi {
    pub fn new(http: HttpClient, api_base: &str) -> Self {
        Self { http, api_base: api_base.trim_end_matches('/').to_owned() }
    }

    pub fn api_base(&self) -> &str {
        &self.api_base
    }

    /// A request with the key as a bearer. The guard's refusal reads like any other failure to
    /// connect.
    fn request(&self, method: Method, path: &str, key: &Secret) -> Result<reqwest::RequestBuilder, String> {
        let url = format!("{}{path}", self.api_base);
        let request = self.http.request(method, &url).map_err(|error| match error {
            NetError::Http(error) => format!("could not reach openai: {}", plain(&error)),
            other => format!("could not reach openai: {other}"),
        })?;
        Ok(request.bearer_auth(key.expose()))
    }

    /// Proves the key can use `model` without spending anything: `GET /v1/models/{model}`.
    pub async fn check_key(&self, key: &Secret, model: &str) -> Result<(), String> {
        if key.is_empty() {
            return Err(NO_KEY.to_owned());
        }
        let response = self
            .request(Method::GET, &format!("/v1/models/{model}"), key)?
            .timeout(CHECK_TIMEOUT)
            .send()
            .await
            .map_err(|error| format!("could not reach openai: {}", plain(&error)))?;
        let status = response.status().as_u16();
        if response.status().is_success() {
            return Ok(());
        }
        let text = response.text().await.unwrap_or_default();
        Err(api_error(status, &text, model))
    }

    /// One streamed completion. `body` is [`request_body`]'s; every text delta goes to
    /// `on_delta`, the whole reply comes back at the end. Setting `cancelled` ends it with
    /// [`CANCELLED`] within [`CANCEL_POLL`]. A stream that ends without `response.completed`
    /// is an error, not a short answer.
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
        let model = body["model"].as_str().unwrap_or_default().to_owned();
        let stopped = || cancelled.load(Ordering::Relaxed);
        let send = self
            .request(Method::POST, "/v1/responses", key)?
            .header("content-type", "application/json")
            .header("accept", "text/event-stream")
            .body(body.to_string())
            .send();
        tokio::pin!(send);
        let mut response = loop {
            if stopped() {
                return Err(CANCELLED.to_owned());
            }
            match tokio::time::timeout(CANCEL_POLL, &mut send).await {
                Ok(response) => {
                    break response.map_err(|error| format!("could not reach openai: {}", plain(&error)))?;
                }
                Err(_) => continue,
            }
        };
        let status = response.status().as_u16();
        if !response.status().is_success() {
            let text = response.text().await.unwrap_or_default();
            return Err(api_error(status, &text, &model));
        }
        let mut lines = SseData::default();
        let mut reply = String::new();
        let mut idle = Duration::ZERO;
        loop {
            if stopped() {
                return Err(CANCELLED.to_owned());
            }
            let chunk = match tokio::time::timeout(CANCEL_POLL, response.chunk()).await {
                Ok(chunk) => {
                    chunk.map_err(|error| format!("the connection to openai dropped: {}", plain(&error)))?
                }
                Err(_) => {
                    idle += CANCEL_POLL;
                    if idle >= STREAM_IDLE {
                        return Err("the connection to openai dropped: nothing arrived.".to_owned());
                    }
                    continue;
                }
            };
            idle = Duration::ZERO;
            let Some(chunk) = chunk else { return Err(UNFINISHED.to_owned()) };
            for data in lines.push(&chunk) {
                match parse_event(&data)? {
                    Event::Text(text) => {
                        reply.push_str(&text);
                        on_delta(&text);
                    }
                    Event::Completed(tokens) => return Ok(Completion { text: reply, tokens }),
                    Event::Nothing => {}
                }
            }
        }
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

    use raven_core::refine::{REFINE_SYSTEM_PROMPT, refine_messages};

    use super::*;
    use crate::Policy;

    const KEY: &str = "sk-proj-test-0123456789";

    #[test]
    fn the_body_is_the_responses_request_of_plan_section_5() {
        let messages = refine_messages("met w/ sam", 1, 1, false);
        let body = request_body(&messages, MODEL_ID, DEFAULT_EFFORT);
        let keys: Vec<&str> = body.as_object().expect("object").keys().map(String::as_str).collect();
        assert_eq!(
            keys,
            ["model", "instructions", "input", "reasoning", "max_output_tokens", "store", "stream"]
        );
        assert_eq!(body["model"], "gpt-6-luna");
        assert_eq!(body["instructions"], REFINE_SYSTEM_PROMPT);
        assert_eq!(body["input"], json!([{ "role": "user", "content": messages[1].content }]));
        assert_eq!(body["reasoning"], json!({ "effort": "low" }));
        assert_eq!(body["max_output_tokens"], 16_000);
        assert_eq!(body["store"], false);
        assert_eq!(body["stream"], true);
        assert!(body.get("temperature").is_none());

        let turns_only = request_body(&messages[1..], "gpt-6-sol", "none");
        assert!(turns_only.get("instructions").is_none(), "no system message, no instructions");
        assert_eq!(
            (turns_only["model"].as_str(), turns_only["reasoning"]["effort"].as_str()),
            (Some("gpt-6-sol"), Some("none"))
        );
    }

    #[test]
    fn a_test_server_must_be_loopback_or_it_is_ignored() {
        assert_eq!(api_base(None), API_BASE);
        assert_eq!(api_base(Some("  ")), API_BASE);
        assert_eq!(api_base(Some("http://127.0.0.1:4010/")), "http://127.0.0.1:4010");
        assert_eq!(api_base(Some("http://localhost:4010")), "http://localhost:4010");
        for elsewhere in [
            "https://api.openai.com",
            "https://example.com",
            "http://localhost.example.com",
            "http://10.0.0.2:4010",
        ] {
            assert_eq!(api_base(Some(elsewhere)), API_BASE, "{elsewhere}");
        }
    }

    #[test]
    fn usage_adds_up_and_prices_each_response() {
        let mut usage = Usage::default();
        usage.add(MODEL_ID, Tokens { input: 1712, cached: 0, output: 1540 });
        usage.add(MODEL_ID, Tokens { input: 1000, cached: 500, output: 10 });
        assert_eq!(usage.tokens, Tokens { input: 2712, cached: 500, output: 1550 });
        assert_eq!(usage.responses, 2);
        assert_eq!(usage.nanos, Some(1712 * 100 + 1540 * 500 + 500 * 100 + 500 * 10 + 10 * 500));
        assert_eq!(usage.line(), "gpt-6-luna · 2 712 in (500 cached) · 1 550 out · $0.0010");
        let mut other = Usage::default();
        other.add("gpt-6-sol", Tokens { input: 1, cached: 0, output: 1 });
        assert_eq!(other.line(), "gpt-6-sol · 1 in · 1 out");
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

    fn client(origin: &str) -> OpenAi {
        OpenAi::new(HttpClient::new(Policy::LoopbackOnly).expect("client"), origin)
    }

    /// The guard of plan §5: under `cfg(test)` (and `RAVEN_TUI_LOOPBACK_ONLY=1`) a request to
    /// `https://api.openai.com` is refused and recorded before any socket opens.
    #[test]
    fn the_real_api_is_refused_under_the_guard_before_any_socket() {
        assert_eq!(Policy::from_env(), Policy::LoopbackOnly, "the guard is always on in this crate's tests");
        let http = HttpClient::new(Policy::from_env()).expect("client");
        let openai = OpenAi::new(http.clone(), &api_base(None));
        let key = Secret::new("sk-proj-never-sent");
        let cancelled = AtomicBool::new(false);
        let (check, complete) = runtime().block_on(async {
            let body = request_body(&refine_messages("text", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
            (
                openai.check_key(&key, MODEL_ID).await,
                openai.complete(&key, &body, &mut |_| {}, &cancelled).await,
            )
        });
        assert_eq!(
            check.expect_err("refused"),
            "could not reach openai: blocked a request to https://api.openai.com/v1/models/gpt-6-luna: \
             this run may only reach loopback"
        );
        assert_eq!(
            complete.expect_err("refused"),
            "could not reach openai: blocked a request to https://api.openai.com/v1/responses: \
             this run may only reach loopback"
        );
        assert_eq!(http.requests(), 0, "nothing was sent");
        assert_eq!(
            http.blocked(),
            ["https://api.openai.com/v1/models/gpt-6-luna", "https://api.openai.com/v1/responses"]
        );
    }

    #[test]
    fn a_completion_streams_its_deltas_and_counts_its_tokens() {
        let (origin, requests) = serve_once(sse(&[
            r#"{"type":"response.created","response":{"id":"resp_1","status":"in_progress"}}"#,
            r###"{"type":"response.output_text.delta","delta":"## Pl"}"###,
            r#"{"type":"response.reasoning_summary_text.delta","delta":"hm"}"#,
            r#"{"type":"response.output_text.delta","delta":"an"}"#,
            r###"{"type":"response.output_text.done","text":"## Plan"}"###,
            r#"{"type":"response.completed","response":{"usage":{"input_tokens":1712,"input_tokens_details":{"cached_tokens":0},"output_tokens":1540}}}"#,
        ]));
        let body = request_body(&refine_messages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
        let mut deltas = Vec::new();
        let cancelled = AtomicBool::new(false);
        let done = runtime()
            .block_on(client(&origin).complete(
                &Secret::new(KEY),
                &body,
                &mut |delta| deltas.push(delta.to_owned()),
                &cancelled,
            ))
            .expect("completes");
        assert_eq!(deltas, ["## Pl", "an"]);
        assert_eq!(done.text, "## Plan");
        assert_eq!(done.tokens, Tokens { input: 1712, cached: 0, output: 1540 });

        let request = requests.recv().expect("the request");
        let (head, sent) = request.split_once("\r\n\r\n").expect("a head and a body");
        let head = head.to_ascii_lowercase();
        assert!(head.starts_with("post /v1/responses http/1.1"), "{head}");
        assert!(head.contains(&format!("authorization: bearer {}", KEY.to_ascii_lowercase())), "{head}");
        assert!(head.contains("content-type: application/json"), "{head}");
        assert!(head.contains("accept: text/event-stream"), "{head}");
        assert!(!head.contains("x-api-key") && !head.contains("anthropic"), "{head}");
        assert_eq!(serde_json::from_str::<Value>(sent).expect("json"), body);
        assert!(!sent.contains(KEY), "the key is a header, never in the body");
    }

    #[test]
    fn a_stream_that_ends_before_completed_is_an_error() {
        let (origin, _requests) =
            serve_once(sse(&[r###"{"type":"response.output_text.delta","delta":"## half"}"###]));
        let body = request_body(&refine_messages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
        let result = runtime().block_on(client(&origin).complete(
            &Secret::new(KEY),
            &body,
            &mut |_| {},
            &AtomicBool::new(false),
        ));
        assert_eq!(result, Err(UNFINISHED.to_owned()));
    }

    #[test]
    fn errors_say_what_to_do() {
        let answer = |status: &str, body: &str| {
            format!("HTTP/1.1 {status}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len())
        };
        let key = Secret::new(KEY);
        let body = request_body(&refine_messages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
        let complete = |origin: &str| {
            runtime().block_on(client(origin).complete(&key, &body, &mut |_| {}, &AtomicBool::new(false)))
        };

        let (origin, requests) = serve_once(answer(
            "401 Unauthorized",
            r#"{"error":{"message":"Incorrect API key provided","type":"invalid_request_error","code":"invalid_api_key"}}"#,
        ));
        let refused = runtime().block_on(client(&origin).check_key(&key, MODEL_ID)).expect_err("refused");
        assert_eq!(refused, REJECTED_KEY);
        let request = requests.recv().expect("the request");
        assert!(request.starts_with("GET /v1/models/gpt-6-luna HTTP/1.1"), "{request}");
        assert!(request.to_ascii_lowercase().contains("authorization: bearer sk-proj-test"), "{request}");

        let (origin, _) = serve_once(answer(
            "404 Not Found",
            r#"{"error":{"message":"The model `gpt-6-luna` does not exist","type":"invalid_request_error","code":"model_not_found"}}"#,
        ));
        let missing = runtime().block_on(client(&origin).check_key(&key, MODEL_ID)).expect_err("missing");
        assert_eq!(missing, "this key cannot use gpt-6-luna.");

        let (origin, _) = serve_once(answer("200 OK", r#"{"id":"gpt-6-luna","object":"model"}"#));
        assert_eq!(runtime().block_on(client(&origin).check_key(&key, MODEL_ID)), Ok(()));

        for (status, body, sentence) in [
            (
                "429 Too Many Requests",
                r#"{"error":{"type":"insufficient_quota","code":"insufficient_quota","message":"q"}}"#,
                OUT_OF_CREDIT,
            ),
            (
                "429 Too Many Requests",
                r#"{"error":{"type":"requests","code":"rate_limit_exceeded","message":"r"}}"#,
                RATE_LIMITED,
            ),
            ("500 Internal Server Error", "", UNAVAILABLE),
            ("502 Bad Gateway", "<html>", UNAVAILABLE),
        ] {
            let (origin, _) = serve_once(answer(status, body));
            assert_eq!(complete(&origin), Err(sentence.to_owned()), "{status}");
        }

        // Nobody listening: a network failure says it could not reach openai, without the key
        // or the address.
        let closed = TcpListener::bind("127.0.0.1:0").expect("binds");
        let origin = format!("http://{}", closed.local_addr().expect("address"));
        drop(closed);
        let unreachable = runtime().block_on(client(&origin).check_key(&key, MODEL_ID)).expect_err("down");
        assert!(unreachable.starts_with("could not reach openai: "), "{unreachable}");
        assert!(!unreachable.contains("sk-proj") && !unreachable.contains("127.0.0.1"), "{unreachable}");
        assert!(complete(&origin).expect_err("down").starts_with("could not reach openai: "));

        // No key, no request.
        let none =
            runtime().block_on(client(&origin).check_key(&Secret::default(), MODEL_ID)).expect_err("no key");
        assert_eq!(none, NO_KEY);
        let none = runtime().block_on(client(&origin).complete(
            &Secret::default(),
            &body,
            &mut |_| {},
            &AtomicBool::new(false),
        ));
        assert_eq!(none, Err(NO_KEY.to_owned()));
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
                let _ = stream
                    .write_all(sse(&[r#"{"type":"response.output_text.delta","delta":"one"}"#]).as_bytes());
                let _ = stream.flush();
                let _ = held.recv_timeout(Duration::from_secs(20));
            }
        });
        let body = request_body(&refine_messages("plan", 1, 1, false), MODEL_ID, DEFAULT_EFFORT);
        let cancelled = AtomicBool::new(false);
        let began = std::time::Instant::now();
        let result = runtime().block_on(client(&origin).complete(
            &Secret::new(KEY),
            &body,
            &mut |_| cancelled.store(true, Ordering::Relaxed),
            &cancelled,
        ));
        assert_eq!(result, Err(CANCELLED.to_owned()));
        assert!(began.elapsed() < Duration::from_secs(5), "took {:?}", began.elapsed());
        drop(release);
    }
}
