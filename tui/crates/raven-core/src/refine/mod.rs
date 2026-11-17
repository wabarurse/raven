//! "Refine": a model rewrites a note's rough text as clean, structured markdown — same content,
//! spelling and grammar fixed. A port of `shared/notesEngine/src/refine.ts`, held to it by
//! `golden/expected/refine.json`. Nothing here reaches the network: the model comes in through
//! [`RefineModel`], and [`RefineManager`] — the model's setup state plus a queue of refines,
//! one per note — is the state the screens render.

pub(crate) mod js;
mod manager;
mod prompt;
mod report;
mod run;
mod segment;
mod tidy;

#[cfg(test)]
mod golden;

pub use manager::{
    ModelStatus, RefineJob, RefineManager, RefineRange, RefineState, RefineWork, is_refine_busy,
};
pub use prompt::{
    ChatMessage, REFINE_CHUNK_CHARS, REFINE_MIN_SELECTION, REFINE_SYSTEM_PROMPT, Role, refine_messages,
};
pub use report::{
    REFINE_MIN_COVERAGE, RefineReport, copied_share, invented_content, refine_needs_check, refine_report,
    refine_summary,
};
pub use run::{NOTHING_TO_ORGANIZE, OnOutput, RefineModel, refine_markdown};
pub use segment::{RefineSegment, SegmentKind, segment_for_refine};
pub use tidy::{clean_model_output, force_lowercase, has_structure, polish_markdown, starts_block};
