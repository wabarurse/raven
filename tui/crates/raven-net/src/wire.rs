//! Wire shapes of `GET /api/sync/pull` and `POST /api/sync/push` — a port of
//! `shared/notesEngine/src/sync/wire.ts`, which must stay in step with
//! `backend/internal/sync/types.go`. Timestamps stay strings: the engine stores what the
//! server sends, as the TypeScript does, and never re-renders a time.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SyncNoteWire {
    /// The revision this device last agreed on with the server; `null` for a note it never synced.
    pub base_updated_at: Option<String>,
    pub id: String,
    /// Always sent on a push. An older server may leave it out of a pull.
    pub title: Option<String>,
    pub content: String,
    pub is_pinned: bool,
    /// WAB-45 — the note's web page is served only while this is true.
    pub is_public: bool,
    pub is_deleted: bool,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SyncFilePullWire {
    pub id: String,
    pub name: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub url: String,
    pub thumbnail_url: Option<String>,
    pub is_pinned: bool,
    pub is_deleted: bool,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct SyncFilePushWire {
    pub id: String,
    pub name: String,
    pub ext: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub has_thumbnail: bool,
    pub is_pinned: bool,
    pub is_deleted: bool,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PullResponse {
    /// The server's revision. An older server leaves it out, and the cursor then stays put.
    pub cursor: Option<String>,
    pub server_time: Option<String>,
    pub notes: Vec<SyncNoteWire>,
    pub files: Vec<SyncFilePullWire>,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PushRequest {
    pub client_time: String,
    pub notes: Vec<SyncNoteWire>,
    pub files: Vec<SyncFilePushWire>,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(default)]
pub struct Applied {
    pub notes: usize,
    pub files: usize,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PushResponse {
    pub server_time: Option<String>,
    pub applied: Option<Applied>,
    /// The rows as the server now holds them. An older server leaves this out.
    pub notes: Option<Vec<SyncNoteWire>>,
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_json_names_are_the_typescript_ones() {
        let note = SyncNoteWire {
            base_updated_at: None,
            id: "n".into(),
            title: Some("t".into()),
            content: "c".into(),
            is_pinned: true,
            is_public: false,
            is_deleted: false,
            created_at: "2026-01-01T00:00:00.000Z".into(),
            updated_at: "2026-01-02T00:00:00.000Z".into(),
        };
        let request = PushRequest { client_time: "now".into(), notes: vec![note], files: vec![] };
        assert_eq!(
            serde_json::to_string(&request).expect("serialises"),
            r#"{"clientTime":"now","notes":[{"baseUpdatedAt":null,"id":"n","title":"t","content":"c","isPinned":true,"isPublic":false,"isDeleted":false,"createdAt":"2026-01-01T00:00:00.000Z","updatedAt":"2026-01-02T00:00:00.000Z"}],"files":[]}"#
        );
        let file =
            SyncFilePushWire { id: "f".into(), ext: "pdf".into(), has_thumbnail: true, ..Default::default() };
        let json = serde_json::to_value(&file).expect("serialises");
        for key in [
            "id",
            "name",
            "ext",
            "mimeType",
            "sizeBytes",
            "hasThumbnail",
            "isPinned",
            "isDeleted",
            "createdAt",
            "updatedAt",
        ] {
            assert!(json.get(key).is_some(), "{key}");
        }
    }

    #[test]
    fn a_sparse_or_older_answer_still_parses() {
        let pull: PullResponse = serde_json::from_str(
            r#"{"serverTime":"2026-01-01T00:00:00Z","notes":[{"id":"a","content":"x","createdAt":"c","updatedAt":"u","extra":1}],"files":[{"id":"f","name":"a.png","mimeType":"image/png","sizeBytes":3,"url":"http://h/api/files/f/content","thumbnailUrl":null,"createdAt":"c","updatedAt":"u"}]}"#,
        )
        .expect("parses");
        assert_eq!(pull.cursor, None);
        assert_eq!(pull.notes[0].title, None);
        assert!(!pull.notes[0].is_deleted);
        assert_eq!(pull.files[0].thumbnail_url, None);

        let push: PushResponse =
            serde_json::from_str(r#"{"serverTime":"t","applied":{"notes":1,"files":0}}"#).expect("parses");
        assert_eq!(push.applied, Some(Applied { notes: 1, files: 0 }));
        assert_eq!(push.notes, None);
        let empty: PushResponse = serde_json::from_str("{}").expect("parses");
        assert_eq!(empty.applied, None);
    }
}
