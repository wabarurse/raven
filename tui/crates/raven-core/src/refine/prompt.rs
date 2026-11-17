//! What the model is told: the system prompt and the user turn, word for word the TypeScript's
//! (`golden/expected/refine.json` holds both sides to that).

use serde::Serialize;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Role {
    System,
    User,
    Assistant,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct ChatMessage {
    pub role: Role,
    pub content: String,
}

/// A highlighted piece shorter than this gives the model too little: it invents a document
/// around it.
pub const REFINE_MIN_SELECTION: usize = 40;

/// Characters of note text per request. Claude reads far more than this, but one reply per
/// chunk keeps the stream (and a cancelled run) short; nearly every note is one chunk.
pub const REFINE_CHUNK_CHARS: usize = 30_000;

/// The rules, once, as the system prompt. Everything the user turn then needs is the text
/// itself. What a model still gets wrong — a chatty first line, a fence around the answer,
/// scattered separators — `clean_model_output` and `polish_markdown` fix afterwards;
/// `force_lowercase` keeps the author's no-capitals style.
pub const REFINE_SYSTEM_PROMPT: &str = "You rewrite a person's rough notes as clean, well-organized Markdown. The reader is the author, so the notes must say exactly what they said, only tidier.

Rules:
- Keep every fact, name, number, date, link, id and to-do. Fix spelling and grammar. Add nothing: no advice, no examples, no filler, no introduction, no closing line, no title.
- Group related points under short \"## \" headings, with \"### \" when a section has parts. Use \"- \" bullets for lists, \"1. \" for ordered steps, \"- [ ] \" for things to do, **bold** for key terms and \"> \" for quotes.
- Always look for a chance to use a table. Whenever the notes compare things, pair names with values, list options with their pros and cons, or repeat the same kind of detail for several items (people and roles, dates and events, prices, specs, steps and owners), put them in a GFM table with a header row and one row per item. Keep it to a table only when that reads better than a list; cells hold short values, not sentences.
- Keep `code`, [[wiki links]], [text](url) links, #tags and @mentions exactly as written. Never invent a link.
- Short notes stay short: a line or two becomes a line or two, not an essay. A few scattered words stay a short list.
- Reply with the Markdown only — no preamble and no code fence around the whole answer.";

/// The author writes everything in lowercase and wants a refine to read the same — no capitals,
/// headings and sentence starts included. Asked for in every user turn; `force_lowercase` then
/// catches what still slips through.
const LOWERCASE_INSTRUCTIONS: &str = " The author writes everything in lowercase on purpose: write everything in lowercase too, headings and sentence starts included, names as well. Keep only all-caps acronyms (PDF, SQL), code and links as they are.";

/// The user turn for the whole note (or one part of it): the task in a line, then the text.
fn note_instructions(part: usize, parts: usize) -> String {
    let rest = if parts > 1 {
        format!(" This is part {part} of {parts} of one note; organize just this part.")
    } else {
        String::new()
    };
    format!("Organize these notes into well-structured Markdown.{rest}{LOWERCASE_INSTRUCTIONS}\n\nNotes:\n")
}

/// A highlighted piece sits inside a note, so it gets bullets, never headings: break it into
/// its points, one bullet each, nothing of the model's own.
fn selection_instructions() -> String {
    format!(
        "Break this piece of a note into its separate points and write each as a \"- \" bullet (\"- [ ] \" if it is something to do). Fix spelling, keep every detail, add nothing. Do not write a heading or any sentence of your own.{LOWERCASE_INSTRUCTIONS}\n\nText:\n"
    )
}

pub fn refine_messages(text: &str, part: usize, parts: usize, selection: bool) -> Vec<ChatMessage> {
    let instructions = if selection { selection_instructions() } else { note_instructions(part, parts) };
    vec![
        ChatMessage { role: Role::System, content: REFINE_SYSTEM_PROMPT.to_owned() },
        ChatMessage { role: Role::User, content: instructions + text },
    ]
}
