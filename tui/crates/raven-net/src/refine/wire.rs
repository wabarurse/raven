//! OpenAI's wire format for ✦ refine (v2 plan §5): the Responses API's server-sent events, its
//! error bodies turned into sentences a person can act on, and what a completion costs.
//!
//! The SSE line splitter is v1's (`desktop/src-tauri/src/refine.rs`, copied in phase 10); the
//! Anthropic event decoder that sat next to it is gone with the Anthropic client.

use serde_json::Value;

/// Splits a server-sent-events byte stream into the payloads of its `data:` lines, whatever
/// chunk boundaries the network picked (a multi-byte character may be cut in two; a line may
/// arrive in pieces).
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

/// The token counts of one response (`response.completed` → `response.usage`). `input`
/// includes `cached`, as OpenAI counts them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Tokens {
    pub input: u64,
    pub cached: u64,
    pub output: u64,
}

/// What one `data:` payload means to us.
#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    /// `response.output_text.delta`.
    Text(String),
    /// `response.completed`: the answer is whole; what it cost.
    Completed(Tokens),
    /// Everything else (`response.created`, `response.in_progress`, the `.done` events, …).
    Nothing,
}

pub const OUT_OF_CREDIT: &str = "the openai account is out of credit.";
pub const RATE_LIMITED: &str = "openai's rate limit was hit — try again in a moment.";
pub const UNAVAILABLE: &str = "openai is having trouble — try again in a moment.";
pub const REJECTED_KEY: &str = "openai did not accept that api key.";
pub const DECLINED: &str = "openai declined to rewrite this note.";
pub const CUT_SHORT: &str = "the answer was cut short — the note is too long for one rewrite.";
pub const UNFINISHED: &str = "the connection to openai dropped before the answer was finished.";

/// The model a key cannot use (a 404 on `/v1/models/{id}` or `/v1/responses`).
pub fn cannot_use(model: &str) -> String {
    format!("this key cannot use {model}.")
}

/// OpenAI's error body is `{"error":{"message":…,"type":…,"code":…}}`; an `error` event in a
/// stream carries the same fields at the top level.
fn error_fields(value: &Value) -> (Option<&str>, Option<&str>, Option<&str>) {
    let error = value.get("error").filter(|error| error.is_object()).unwrap_or(value);
    let field = |name: &str| error.get(name).and_then(Value::as_str).filter(|text| !text.is_empty());
    (field("message"), field("type"), field("code"))
}

/// Says what the user can do about an HTTP error from OpenAI.
pub fn api_error(status: u16, body: &str, model: &str) -> String {
    let parsed = serde_json::from_str::<Value>(body).unwrap_or(Value::Null);
    let (message, kind, code) = error_fields(&parsed);
    let quota = kind == Some("insufficient_quota") || code == Some("insufficient_quota");
    match status {
        401 => REJECTED_KEY.to_owned(),
        403 => match message {
            Some(message) => format!("openai refused the request: {message}"),
            None => "openai refused the request (http 403).".to_owned(),
        },
        404 => cannot_use(model),
        429 if quota => OUT_OF_CREDIT.to_owned(),
        429 => RATE_LIMITED.to_owned(),
        500..=599 => UNAVAILABLE.to_owned(),
        _ => message.map_or_else(|| format!("openai answered http {status}."), str::to_owned),
    }
}

/// One `data:` payload of a `stream: true` response. A failure inside the stream — `error`,
/// `response.failed`, `response.incomplete`, a refusal — is an error.
pub fn parse_event(data: &str) -> Result<Event, String> {
    let Ok(event) = serde_json::from_str::<Value>(data) else {
        return Ok(Event::Nothing); // "[DONE]"-style sentinels, keep-alives
    };
    let tokens = |path: &str| event.pointer(path).and_then(Value::as_u64).unwrap_or(0);
    match event.get("type").and_then(Value::as_str) {
        Some("response.output_text.delta") => Ok(event
            .get("delta")
            .and_then(Value::as_str)
            .filter(|text| !text.is_empty())
            .map_or(Event::Nothing, |text| Event::Text(text.to_owned()))),
        Some("response.completed") => Ok(Event::Completed(Tokens {
            input: tokens("/response/usage/input_tokens"),
            cached: tokens("/response/usage/input_tokens_details/cached_tokens"),
            output: tokens("/response/usage/output_tokens"),
        })),
        Some("response.refusal.done") => Err(DECLINED.to_owned()),
        Some("response.incomplete") => {
            Err(match event.pointer("/response/incomplete_details/reason").and_then(Value::as_str) {
                Some("content_filter") => DECLINED.to_owned(),
                Some("max_output_tokens") | None => CUT_SHORT.to_owned(),
                Some(other) => format!("the answer was cut short ({other})."),
            })
        }
        Some("response.failed") => {
            let failure = event.pointer("/response/error").cloned().unwrap_or(Value::Null);
            Err(stream_error(&failure, "openai could not finish the answer."))
        }
        Some("error") => Err(stream_error(&event, "openai reported an error.")),
        _ => Ok(Event::Nothing),
    }
}

/// An error inside a stream: the codes that have a sentence get it, the rest say what OpenAI said.
fn stream_error(value: &Value, fallback: &str) -> String {
    let (message, kind, code) = error_fields(value);
    let said = |name: &str| kind == Some(name) || code == Some(name);
    if said("insufficient_quota") {
        OUT_OF_CREDIT.to_owned()
    } else if said("rate_limit_exceeded") {
        RATE_LIMITED.to_owned()
    } else if said("server_error") {
        UNAVAILABLE.to_owned()
    } else {
        message.unwrap_or(fallback).to_owned()
    }
}

/// The model whose list price is below (developers.openai.com/api/docs/models/gpt-6-luna,
/// read 2026-11-15): $0.10 input, $0.01 cached input, $0.50 output per million tokens —
/// in nano-dollars per token, so sums stay exact.
pub const PRICED_MODEL: &str = "gpt-6-luna";
const NANO_IN: u64 = 100;
const NANO_CACHED: u64 = 10;
const NANO_OUT: u64 = 500;
/// A request with more input than this is priced at 2× input (and cached) and 1.5× output.
pub const LONG_PROMPT: u64 = 272_000;

/// What one response cost, in nano-dollars — `None` for a model whose price is not known here.
pub fn cost_nanos(model: &str, tokens: Tokens) -> Option<u64> {
    if model != PRICED_MODEL {
        return None;
    }
    let cached = tokens.cached.min(tokens.input);
    let input = (tokens.input - cached) * NANO_IN + cached * NANO_CACHED;
    let output = tokens.output * NANO_OUT;
    Some(if tokens.input > LONG_PROMPT { input * 2 + output * 3 / 2 } else { input + output })
}

/// `12431` → `12 431`, as the usage line writes counts.
pub fn grouped(n: u64) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (index, digit) in digits.chars().enumerate() {
        if index > 0 && (digits.len() - index).is_multiple_of(3) {
            out.push(' ');
        }
        out.push(digit);
    }
    out
}

/// The usage line: `gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016`.
pub fn usage_line(model: &str, tokens: Tokens, nanos: Option<u64>) -> String {
    let mut line = format!("{model} · {} in", grouped(tokens.input));
    if tokens.cached > 0 {
        line.push_str(&format!(" ({} cached)", grouped(tokens.cached)));
    }
    line.push_str(&format!(" · {} out", grouped(tokens.output)));
    if let Some(nanos) = nanos {
        line.push_str(&format!(" · ${:.4}", nanos as f64 / 1e9));
    }
    line
}

#[cfg(test)]
mod tests {
    use super::*;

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
    fn events_yield_text_usage_or_errors() {
        assert_eq!(
            parse_event(
                r###"{"type":"response.output_text.delta","item_id":"m","output_index":0,"content_index":0,"delta":"## Plan","sequence_number":3}"###
            ),
            Ok(Event::Text("## Plan".into()))
        );
        assert_eq!(parse_event(r#"{"type":"response.output_text.delta","delta":""}"#), Ok(Event::Nothing));
        assert_eq!(parse_event(r#"{"type":"response.created","response":{"id":"r"}}"#), Ok(Event::Nothing));
        assert_eq!(parse_event(r#"{"type":"response.output_text.done","text":"x"}"#), Ok(Event::Nothing));
        assert_eq!(
            parse_event(
                r#"{"type":"response.completed","response":{"usage":{"input_tokens":12431,"input_tokens_details":{"cached_tokens":8000},"output_tokens":2210,"output_tokens_details":{"reasoning_tokens":64}}}}"#
            ),
            Ok(Event::Completed(Tokens { input: 12431, cached: 8000, output: 2210 }))
        );
        assert_eq!(
            parse_event(
                r#"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"max_output_tokens"}}}"#
            ),
            Err(CUT_SHORT.into())
        );
        assert_eq!(
            parse_event(
                r#"{"type":"response.incomplete","response":{"incomplete_details":{"reason":"content_filter"}}}"#
            ),
            Err(DECLINED.into())
        );
        assert_eq!(parse_event(r#"{"type":"response.refusal.done","refusal":"no"}"#), Err(DECLINED.into()));
        assert_eq!(
            parse_event(
                r#"{"type":"response.failed","response":{"error":{"code":"server_error","message":"boom"}}}"#
            ),
            Err(UNAVAILABLE.into())
        );
        assert_eq!(
            parse_event(
                r#"{"type":"response.failed","response":{"error":{"code":"invalid_prompt","message":"bad prompt"}}}"#
            ),
            Err("bad prompt".into())
        );
        assert_eq!(
            parse_event(
                r#"{"type":"error","code":"rate_limit_exceeded","message":"slow down","param":null}"#
            ),
            Err(RATE_LIMITED.into())
        );
        assert_eq!(
            parse_event(r#"{"type":"error","code":"insufficient_quota","message":"quota"}"#),
            Err(OUT_OF_CREDIT.into())
        );
        assert_eq!(parse_event(r#"{"type":"error","message":"odd"}"#), Err("odd".into()));
        assert_eq!(parse_event("[DONE]"), Ok(Event::Nothing));
    }

    #[test]
    fn api_errors_say_what_to_do() {
        let body = |kind: &str, code: &str| {
            format!(r#"{{"error":{{"message":"m-{kind}","type":"{kind}","param":null,"code":"{code}"}}}}"#)
        };
        let model = "gpt-6-luna";
        assert_eq!(api_error(401, &body("invalid_request_error", "invalid_api_key"), model), REJECTED_KEY);
        assert_eq!(
            api_error(404, &body("invalid_request_error", "model_not_found"), model),
            "this key cannot use gpt-6-luna."
        );
        assert_eq!(api_error(429, &body("insufficient_quota", "insufficient_quota"), model), OUT_OF_CREDIT);
        assert_eq!(api_error(429, &body("requests", "rate_limit_exceeded"), model), RATE_LIMITED);
        assert_eq!(api_error(429, "", model), RATE_LIMITED);
        assert_eq!(api_error(500, "not json", model), UNAVAILABLE);
        assert_eq!(api_error(503, "", model), UNAVAILABLE);
        assert_eq!(
            api_error(403, &body("permission", "unsupported_country"), model),
            "openai refused the request: m-permission"
        );
        assert_eq!(api_error(400, &body("invalid_request_error", "x"), model), "m-invalid_request_error");
        assert_eq!(api_error(400, "", model), "openai answered http 400.");
    }

    #[test]
    fn the_usage_line_prices_the_call() {
        let tokens = Tokens { input: 12_431, cached: 8_000, output: 2_210 };
        // (4 431 × 0.10 + 8 000 × 0.01 + 2 210 × 0.50) / 1e6 = $0.0016281
        assert_eq!(cost_nanos("gpt-6-luna", tokens), Some(1_628_100));
        assert_eq!(
            usage_line("gpt-6-luna", tokens, cost_nanos("gpt-6-luna", tokens)),
            "gpt-6-luna · 12 431 in (8 000 cached) · 2 210 out · $0.0016"
        );
        let plain = Tokens { input: 1712, cached: 0, output: 1540 };
        assert_eq!(
            usage_line("gpt-6-luna", plain, cost_nanos("gpt-6-luna", plain)),
            "gpt-6-luna · 1 712 in · 1 540 out · $0.0009"
        );
        // A model whose price is not known here: no cost.
        assert_eq!(cost_nanos("gpt-6-sol", plain), None);
        assert_eq!(usage_line("gpt-6-sol", plain, None), "gpt-6-sol · 1 712 in · 1 540 out");
        // Over 272K input tokens the whole request costs 2× input and 1.5× output.
        let long = Tokens { input: 300_000, cached: 0, output: 1_000 };
        assert_eq!(cost_nanos("gpt-6-luna", long), Some(300_000 * 100 * 2 + 1_000 * 500 * 3 / 2));
        let edge = Tokens { input: LONG_PROMPT, cached: 0, output: 0 };
        assert_eq!(cost_nanos("gpt-6-luna", edge), Some(LONG_PROMPT * 100));
        assert_eq!(grouped(0), "0");
        assert_eq!(grouped(999), "999");
        assert_eq!(grouped(1_000), "1 000");
        assert_eq!(grouped(1_234_567), "1 234 567");
    }
}
