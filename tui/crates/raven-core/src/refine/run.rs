//! `refineMarkdown`: a note through the model, chunk by chunk.

use super::prompt::{ChatMessage, REFINE_CHUNK_CHARS, refine_messages};
use super::report::invented_content;
use super::segment::{SegmentKind, segment_for_refine};
use super::tidy::{clean_model_output, force_lowercase, polish_markdown};

/// What a refine says when the model gave back the note as it was.
pub const NOTHING_TO_ORGANIZE: &str = "nothing to organize here — the note is unchanged.";

/// The one door to the model. The original is async and takes an `AbortSignal`; here the call
/// blocks (it runs on a worker thread) and a cancelled run comes back as an error.
pub trait RefineModel {
    /// Streams one completion: `on_delta` gets every piece as it arrives, the whole reply comes
    /// back at the end. A `system` message, if any, comes first. The error is a message the
    /// user can act on.
    fn complete(
        &mut self,
        messages: &[ChatMessage],
        on_delta: &mut dyn FnMut(&str),
    ) -> Result<String, String>;
}

/// The growing result, after every piece of the reply. `None` skips the work of tidying a
/// half-written answer nobody looks at.
pub type OnOutput<'a> = Option<&'a mut dyn FnMut(&str)>;

/// `[...done, text].filter(Boolean).join('\n\n')`.
fn joined(done: &[String], last: Option<&str>) -> String {
    let parts: Vec<&str> =
        done.iter().map(String::as_str).chain(last).filter(|part| !part.is_empty()).collect();
    parts.join("\n\n")
}

/// One chunk through the model, streamed as it arrives. An answer that invents a document
/// around the note (a one-line note invites that) is dropped and the author's text stands;
/// anything else is kept — the report warns about missing pieces instead.
fn refine_chunk(
    model: &mut dyn RefineModel,
    text: &str,
    messages: &[ChatMessage],
    title: &str,
    selection: bool,
    on_text: &mut dyn FnMut(&str),
    streaming: bool,
) -> Result<String, String> {
    let tidy =
        |reply: &str| force_lowercase(&polish_markdown(&clean_model_output(reply, title), text, selection));
    let mut streamed = String::new();
    let reply = model.complete(messages, &mut |delta| {
        if streaming {
            streamed.push_str(delta);
            on_text(&tidy(&streamed));
        }
    })?;
    let output = tidy(&reply);
    let result = if invented_content(text, &output) { text.to_owned() } else { output };
    on_text(&result);
    Ok(result)
}

/// Runs the whole note through the model, reporting the growing result after every token.
pub fn refine_markdown(
    model: &mut dyn RefineModel,
    source: &str,
    title: &str,
    selection: bool,
    mut on_output: OnOutput<'_>,
) -> Result<String, String> {
    let segments = segment_for_refine(source, REFINE_CHUNK_CHARS);
    let parts = segments.iter().filter(|segment| segment.kind == SegmentKind::Text).count();
    let streaming = on_output.is_some();
    let mut emit = |text: &str| {
        if let Some(on_output) = on_output.as_mut() {
            on_output(text);
        }
    };
    let mut done: Vec<String> = Vec::new();
    let mut part = 0;
    let mut kept = 0;
    for segment in segments {
        if segment.kind == SegmentKind::Verbatim {
            done.push(segment.text);
            emit(&done.join("\n\n"));
            continue;
        }
        part += 1;
        let messages = refine_messages(&segment.text, part, parts, selection);
        let output = refine_chunk(
            model,
            &segment.text,
            &messages,
            title,
            selection,
            &mut |text| emit(&joined(&done, Some(text))),
            streaming,
        )?;
        if output == segment.text {
            kept += 1;
        }
        done.push(output);
    }
    if parts > 0 && kept == parts {
        return Err(NOTHING_TO_ORGANIZE.to_owned());
    }
    let result = joined(&done, None) + "\n";
    emit(&result);
    Ok(result)
}
