//! Shared data shapes — ports of `shared/notesEngine/src/types.ts`.

use serde::{Deserialize, Serialize};

/// A note as the UI sees it. `is_bookmarked` is stored as `is_pinned` (WAB-233): renaming the
/// column would need a migration and break sync, so the store translates.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Note {
    pub id: String,
    pub title: String,
    pub content: String,
    pub is_bookmarked: bool,
    pub is_public: bool,
    pub created_at: String,
    pub updated_at: String,
}
