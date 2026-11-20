//! Commands of phase 10: ✦ refine and "export pdf…". `note.refine` and `note.export_pdf` are
//! the ids the note menu lists.

use super::CommandSpec;
use crate::{export, refine};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "note.refine", title: "refine note or selection", run: refine::refine_note },
    CommandSpec { id: "refine.dismiss", title: "cancel or close the refine", run: refine::dismiss_open },
    CommandSpec { id: "refine.revert", title: "revert the refine", run: refine::revert_open },
    CommandSpec { id: "note.export_pdf", title: "export pdf…", run: export::open_prompt },
    CommandSpec { id: "export.confirm", title: "export to this path", run: export::confirm },
    CommandSpec { id: "export.cancel", title: "cancel the export", run: export::cancel },
    CommandSpec { id: "export.erase", title: "erase in the path", run: export::erase },
];
