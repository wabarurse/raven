//! Anthropic's wire format, copied byte for byte from `desktop/src-tauri/src/refine.rs`: the
//! constants, the error sentences, the server-sent-events decoder, what each event means and
//! the usage line — with the desktop's own unit tests.
//!
//! This file is not formatted (`#[rustfmt::skip]` on its `mod` line) so that it can stay
//! identical to its source: the drift test in `refine/mod.rs` reads the desktop file with
//! `include_str!` and fails unless every block between a `copied` and an `end` marker is found
//! in it verbatim. To change anything here, change the desktop first and copy it again.

use serde_json::Value;

// --- copied: constants ---
pub const API_BASE: &str = "https://api.anthropic.com";
pub const API_VERSION: &str = "2023-06-01";
pub const KEY_FILE: &str = "anthropic-api-key";
/// The free request that proves a key works (`/v1/messages/count_tokens` bills nothing).
pub const CHECK_MODEL: &str = "claude-haiku-5-5";
// --- end ---

// --- copied: wire ---
/// Anthropic's error body is `{"type":"error","error":{"type":…,"message":…}}`; say what the user can do about it.
pub fn api_error(status: u16, body: &str) -> String {
    let detail = serde_json::from_str::<Value>(body).ok().and_then(|v| v.pointer("/error/message").and_then(|m| m.as_str()).map(str::to_string));
    match status {
        401 | 403 => "anthropic did not accept that api key.".into(),
        429 => "anthropic's rate limit was hit — try again in a moment.".into(),
        529 => "anthropic is overloaded right now — try again in a moment.".into(),
        _ => detail.unwrap_or_else(|| format!("anthropic answered http {status}.")),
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
        Some("error") => Err(event.pointer("/error/message").and_then(Value::as_str).unwrap_or("anthropic reported an error.").to_string()),
        Some("message_start") => Ok(Event::Input(tokens("/message/usage/input_tokens") + tokens("/message/usage/cache_read_input_tokens") + tokens("/message/usage/cache_creation_input_tokens"))),
        Some("message_delta") => match event.pointer("/delta/stop_reason").and_then(Value::as_str) {
            Some("refusal") => Err("claude declined to rewrite this note.".into()),
            Some("max_tokens") => Err("the note is too long for one rewrite.".into()),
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
// --- end ---

#[cfg(test)]
mod tests {
    use super::*;

// --- copied: tests ---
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
        assert_eq!(parse_event(r###"{"type":"message_delta","delta":{"stop_reason":"refusal"}}"###), Err("claude declined to rewrite this note.".into()));
        assert_eq!(parse_event(r###"{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"###), Err("Overloaded".into()));
        assert_eq!(parse_event("[DONE]"), Ok(Event::Nothing));
    }

    #[test]
    fn usage_line_prices_the_call() {
        assert_eq!(usage_line("claude-haiku-5-5", 1712, 1540), "[refine] claude-haiku-5-5: 1712 input + 1540 output tokens ≈ $0.0009 (at $0.1/$0.5 per MTok)");
    }

    #[test]
    fn api_errors_say_what_to_do() {
        assert_eq!(api_error(401, r###"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"###), "anthropic did not accept that api key.");
        assert_eq!(api_error(429, ""), "anthropic's rate limit was hit — try again in a moment.");
        assert_eq!(api_error(400, r###"{"type":"error","error":{"type":"invalid_request_error","message":"max_tokens: too large"}}"###), "max_tokens: too large");
        assert_eq!(api_error(500, "not json"), "anthropic answered http 500.");
    }
// --- end ---
}
