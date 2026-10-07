//! ✦ Refine over Claude. The user's Anthropic API key lives here — a private
//! file in the app's data dir, never in the webview, SQLite or sync — and so
//! does the HTTP call: the renderer hands over a Messages API body, the reply
//! streams back as text deltas over a channel, and `refine_cancel` stops a
//! run mid-stream. Model choice and prompts stay in the renderer
//! (desktop/v2/src/lib/claudeRefine.ts); this file only knows Anthropic's wire
//! format.

use serde_json::{json, Value};
use std::collections::HashMap;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use tauri::ipc::Channel;

pub const API_BASE: &str = "https://api.anthropic.com";
pub const API_VERSION: &str = "2023-06-01";
pub const KEY_FILE: &str = "anthropic-api-key";
/// The free request that proves a key works (`/v1/messages/count_tokens` bills nothing).
pub const CHECK_MODEL: &str = "claude-haiku-5-5";

pub struct Refine {
    key_file: PathBuf,
    api_base: String,
    cancels: Mutex<HashMap<String, Arc<AtomicBool>>>,
}

impl Refine {
    pub fn new(data_dir: &Path) -> Self {
        Self::at(data_dir, API_BASE)
    }

    pub fn at(data_dir: &Path, api_base: &str) -> Self {
        Self { key_file: data_dir.join(KEY_FILE), api_base: api_base.trim_end_matches('/').to_string(), cancels: Mutex::default() }
    }

    pub fn read_key(&self) -> Option<String> {
        let key = std::fs::read_to_string(&self.key_file).ok()?;
        let key = key.trim();
        (!key.is_empty()).then(|| key.to_string())
    }

    /// Owner-only from the first byte (0600 on Unix).
    pub fn write_key(&self, key: &str) -> Result<(), String> {
        let key = key.trim();
        if key.is_empty() {
            return Err("Enter an API key.".into());
        }
        let mut options = std::fs::OpenOptions::new();
        options.write(true).create(true).truncate(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.mode(0o600);
        }
        let mut file = options.open(&self.key_file).map_err(|e| e.to_string())?;
        file.write_all(key.as_bytes()).map_err(|e| e.to_string())
    }

    pub fn clear_key(&self) -> Result<(), String> {
        match std::fs::remove_file(&self.key_file) {
            Ok(()) => Ok(()),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(e) => Err(e.to_string()),
        }
    }

    fn url(&self, path: &str) -> String {
        format!("{}{path}", self.api_base)
    }
}

fn http() -> reqwest::Client {
    reqwest::Client::new()
}

fn request(client: &reqwest::Client, url: &str, key: &str, body: &Value) -> reqwest::RequestBuilder {
    client.post(url).header("x-api-key", key).header("anthropic-version", API_VERSION).header("content-type", "application/json").body(body.to_string())
}

/// Anthropic's error body is `{"type":"error","error":{"type":…,"message":…}}`; say what the user can do about it.
pub fn api_error(status: u16, body: &str) -> String {
    let detail = serde_json::from_str::<Value>(body).ok().and_then(|v| v.pointer("/error/message").and_then(|m| m.as_str()).map(str::to_string));
    match status {
        401 | 403 => "Anthropic did not accept that API key.".into(),
        429 => "Anthropic's rate limit was hit — try again in a moment.".into(),
        529 => "Anthropic is overloaded right now — try again in a moment.".into(),
        _ => detail.unwrap_or_else(|| format!("Anthropic answered HTTP {status}.")),
    }
}

/// Splits a server-sent-events byte stream into the payloads of its `data:`
/// lines, whatever chunk boundaries the network picked (a multi-byte character
/// may be cut in two; a line may arrive in pieces).
#[derive(Default)]
pub struct SseData {
    buf: Vec<u8>,
}

impl SseData {
    pub fn push(&mut self, chunk: &[u8]) -> Vec<String> {
        self.buf.extend_from_slice(chunk);
        let mut out = Vec::new();
        while let Some(at) = self.buf.iter().position(|b| *b == b'\n') {
            let line: Vec<u8> = self.buf.drain(..=at).collect();
            let line = String::from_utf8_lossy(&line[..line.len() - 1]);
            let line = line.trim_end_matches('\r');
            if let Some(data) = line.strip_prefix("data:") {
                out.push(data.trim_start().to_string());
            }
        }
        out
    }
}

/// What one `data:` payload means to us.
#[derive(Debug, PartialEq)]
pub enum Event {
    Text(String),
    /// `message_start`: the prompt's size (cached reads counted in).
    Input(u64),
    /// `message_delta`: the reply's size so far (the last one is the total).
    Output(u64),
    Nothing,
}

/// Thinking deltas and the other bookkeeping events carry nothing we show;
/// an `error` event or a refusal is an error.
pub fn parse_event(data: &str) -> Result<Event, String> {
    let event: Value = match serde_json::from_str(data) {
        Ok(v) => v,
        Err(_) => return Ok(Event::Nothing), // "[DONE]"-style sentinels, keep-alives
    };
    let tokens = |path: &str| event.pointer(path).and_then(Value::as_u64).unwrap_or(0);
    match event.get("type").and_then(Value::as_str) {
        Some("content_block_delta") => Ok(event.pointer("/delta/text").and_then(Value::as_str).filter(|t| !t.is_empty()).map(|t| Event::Text(t.to_string())).unwrap_or(Event::Nothing)),
        Some("error") => Err(event.pointer("/error/message").and_then(Value::as_str).unwrap_or("Anthropic reported an error.").to_string()),
        Some("message_start") => Ok(Event::Input(tokens("/message/usage/input_tokens") + tokens("/message/usage/cache_read_input_tokens") + tokens("/message/usage/cache_creation_input_tokens"))),
        Some("message_delta") => match event.pointer("/delta/stop_reason").and_then(Value::as_str) {
            Some("refusal") => Err("Claude declined to rewrite this note.".into()),
            Some("max_tokens") => Err("The note is too long for one rewrite.".into()),
            _ => Ok(Event::Output(tokens("/usage/output_tokens"))),
        },
        _ => Ok(Event::Nothing),
    }
}

/// Haiku 5.5 list price, USD per million tokens (prompts up to 100k), for the log line.
const PRICE_IN: f64 = 0.10;
const PRICE_OUT: f64 = 0.50;

/// One line per completion in the app's stderr (the `tauri dev` log) — cost transparency, nothing in the UI.
pub fn usage_line(model: &str, input: u64, output: u64) -> String {
    let usd = input as f64 * PRICE_IN / 1e6 + output as f64 * PRICE_OUT / 1e6;
    format!("[refine] {model}: {input} input + {output} output tokens ≈ ${usd:.4} (at ${PRICE_IN}/${PRICE_OUT} per MTok)")
}

async fn stream(state: &Refine, key: &str, body: Value, on_delta: &Channel<String>, cancelled: &AtomicBool) -> Result<String, String> {
    let mut res = request(&http(), &state.url("/v1/messages"), key, &body).send().await.map_err(|e| format!("Could not reach Anthropic: {e}"))?;
    let status = res.status().as_u16();
    if !res.status().is_success() {
        let text = res.text().await.unwrap_or_default();
        return Err(api_error(status, &text));
    }
    let mut lines = SseData::default();
    let mut reply = String::new();
    let (mut input, mut output) = (0u64, 0u64);
    while let Some(chunk) = res.chunk().await.map_err(|e| format!("The connection to Anthropic dropped: {e}"))? {
        if cancelled.load(Ordering::Relaxed) {
            return Err("cancelled".into());
        }
        for data in lines.push(&chunk) {
            match parse_event(&data)? {
                Event::Text(text) => {
                    reply.push_str(&text);
                    let _ = on_delta.send(text);
                }
                Event::Input(n) => input = n,
                Event::Output(n) => output = n,
                Event::Nothing => {}
            }
        }
    }
    eprintln!("{}", usage_line(body.get("model").and_then(Value::as_str).unwrap_or("?"), input, output));
    Ok(reply)
}

#[tauri::command]
pub fn refine_has_key(state: tauri::State<'_, Refine>) -> bool {
    state.read_key().is_some()
}

#[tauri::command]
pub fn refine_set_key(state: tauri::State<'_, Refine>, key: String) -> Result<(), String> {
    state.write_key(&key)
}

#[tauri::command]
pub fn refine_clear_key(state: tauri::State<'_, Refine>) -> Result<(), String> {
    state.clear_key()
}

/// Prove the saved key works without spending anything: count the tokens of a one-word message.
#[tauri::command]
pub async fn refine_check_key(state: tauri::State<'_, Refine>) -> Result<(), String> {
    let key = state.read_key().ok_or("Add your Anthropic API key in Settings → Refine.")?;
    let body = json!({ "model": CHECK_MODEL, "messages": [{ "role": "user", "content": "hi" }] });
    let res = request(&http(), &state.url("/v1/messages/count_tokens"), &key, &body).send().await.map_err(|e| format!("Could not reach Anthropic: {e}"))?;
    let status = res.status().as_u16();
    if res.status().is_success() {
        return Ok(());
    }
    let text = res.text().await.unwrap_or_default();
    Err(api_error(status, &text))
}

/// One streamed completion. `body` is the Messages API request (with `stream: true`);
/// every text delta goes down `on_delta`, the whole reply comes back at the end.
#[tauri::command]
pub async fn refine_complete(state: tauri::State<'_, Refine>, id: String, body: Value, on_delta: Channel<String>) -> Result<String, String> {
    let key = state.read_key().ok_or("Add your Anthropic API key in Settings → Refine.")?;
    let cancelled = Arc::new(AtomicBool::new(false));
    state.cancels.lock().unwrap().insert(id.clone(), cancelled.clone());
    let result = stream(&state, &key, body, &on_delta, &cancelled).await;
    state.cancels.lock().unwrap().remove(&id);
    result
}

#[tauri::command]
pub fn refine_cancel(state: tauri::State<'_, Refine>, id: String) {
    if let Some(flag) = state.cancels.lock().unwrap().get(&id) {
        flag.store(true, Ordering::Relaxed);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn key_round_trips_trimmed_and_private() {
        let dir = tempfile::tempdir().unwrap();
        let refine = Refine::new(dir.path());
        assert_eq!(refine.read_key(), None);
        assert!(refine.write_key("   ").is_err());
        refine.write_key("  sk-ant-test\n").unwrap();
        assert_eq!(refine.read_key().as_deref(), Some("sk-ant-test"));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(dir.path().join(KEY_FILE)).unwrap().permissions().mode() & 0o777, 0o600);
        }
        refine.clear_key().unwrap();
        refine.clear_key().unwrap(); // already gone is fine
        assert_eq!(refine.read_key(), None);
    }

    #[test]
    fn sse_data_survives_split_lines_and_split_characters() {
        let mut sse = SseData::default();
        assert_eq!(sse.push(b"event: ping\ndata: {\"a\":1}\r\n"), vec!["{\"a\":1}"]);
        // "é" is two bytes; cut between them, and cut the line itself.
        let text = "data: {\"t\":\"caf\u{e9}\"}\n";
        let bytes = text.as_bytes();
        assert_eq!(sse.push(&bytes[..14]), Vec::<String>::new());
        assert_eq!(sse.push(&bytes[14..]), vec!["{\"t\":\"caf\u{e9}\"}"]);
        assert_eq!(sse.push(b"data: one\ndata:two\n\ndat"), vec!["one", "two"]);
        assert_eq!(sse.push(b"a: three\n"), vec!["three"]);
    }

    #[test]
    fn events_yield_text_or_errors() {
        assert_eq!(parse_event(r###"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":"## Plan"}}"###), Ok(Event::Text("## Plan".into())));
        assert_eq!(parse_event(r###"{"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":"hmm"}}"###), Ok(Event::Nothing));
        assert_eq!(parse_event(r###"{"type":"message_start","message":{"usage":{"input_tokens":1700,"cache_read_input_tokens":12}}}"###), Ok(Event::Input(1712)));
        assert_eq!(parse_event(r###"{"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":1540}}"###), Ok(Event::Output(1540)));
        assert_eq!(parse_event(r###"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"###), Err("Claude declined to rewrite this note.".into()));
        assert_eq!(parse_event(r###"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"###), Err("Overloaded".into()));
        assert_eq!(parse_event("[DONE]"), Ok(Event::Nothing));
    }

    #[test]
    fn usage_line_prices_the_call() {
        assert_eq!(usage_line("claude-haiku-5-5", 1712, 1540), "[refine] claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009 (at $0.1/$0.5 per MTok)");
    }

    #[test]
    fn api_errors_say_what_to_do() {
        assert_eq!(api_error(401, r###"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"###), "Anthropic did not accept that API key.");
        assert_eq!(api_error(429, ""), "Anthropic's rate limit was hit — try again in a moment.");
        assert_eq!(api_error(400, r###"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: too large"}}"###), "max_tokens: too large");
        assert_eq!(api_error(500, "not json"), "Anthropic answered HTTP 500.");
    }
}
