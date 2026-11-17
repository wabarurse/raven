//! Wire shapes of `GET /api/sync/pull` and `POST /api/sync/push` — a port of
//! `shared/notesEngine/src/sync/wire.ts`, which must stay in step with
//! `backend/internal/sync/types.go`. Timestamps stay strings: the engine stores what the
//! server sends, as the TypeScript does, and never re-renders a time.
//!
//! A row of an answer must carry its id, its text, both timestamps and `isDeleted`. The
//! TypeScript gets there by another road: a row without `content`, `createdAt` or `updatedAt`
//! fails its insert on NOT NULL, and the batch with it. Here the answer fails to decode, so
//! nothing of it is stored, the cursor stays and the sync status shows the error. A field read
//! as empty instead would replace a note's text with nothing, or bring a deleted note back.
//! Only what an older server leaves out may be absent: `title`, the two flags it did not have
//! yet, `cursor`, and the rows of a push answer.

use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncNoteWire {
    /// The revision this device last agreed on with the server; `null` for a note it never synced.
    #[serde(default)]
    pub base_updated_at: Option<String>,
    pub id: String,
    /// Always sent on a push. An older server may leave it out of a pull.
    #[serde(default)]
    pub title: Option<String>,
    pub content: String,
    #[serde(default)]
    pub is_pinned: bool,
    /// WAB-45 — the note's web page is served only while this is true.
    #[serde(default)]
    pub is_public: bool,
    pub is_deleted: bool,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SyncFilePullWire {
    pub id: String,
    pub name: String,
    pub mime_type: String,
    pub size_bytes: i64,
    pub url: String,
    #[serde(default)]
    pub thumbnail_url: Option<String>,
    #[serde(default)]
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
#[serde(rename_all = "camelCase")]
pub struct PullResponse {
    /// The server's revision. An older server leaves it out, and the cursor then stays put.
    #[serde(default)]
    pub cursor: Option<String>,
    #[serde(default)]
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
            r#"{"serverTime":"2026-01-01T00:00:00Z","notes":[{"id":"a","content":"x","isDeleted":false,"createdAt":"c","updatedAt":"u","extra":1}],"files":[{"id":"f","name":"a.png","mimeType":"image/png","sizeBytes":3,"url":"http://h/api/files/f/content","isDeleted":true,"createdAt":"c","updatedAt":"u"}]}"#,
        )
        .expect("parses");
        assert_eq!(pull.cursor, None);
        assert_eq!(pull.notes[0].title, None);
        assert!(!pull.notes[0].is_pinned && !pull.notes[0].is_public);
        assert_eq!(pull.files[0].thumbnail_url, None);
        assert!(pull.files[0].is_deleted && !pull.files[0].is_pinned);

        let push: PushResponse =
            serde_json::from_str(r#"{"serverTime":"t","applied":{"notes":1,"files":0}}"#).expect("parses");
        assert_eq!(push.applied, Some(Applied { notes: 1, files: 0 }));
        assert_eq!(push.notes, None);
        let empty: PushResponse = serde_json::from_str("{}").expect("parses");
        assert_eq!(empty.applied, None);
    }

    /// `object` without `field`, as JSON.
    fn without(object: &str, field: &str) -> String {
        let mut value: serde_json::Value = serde_json::from_str(object).expect("json");
        value.as_object_mut().expect("an object").remove(field).expect("the field is there");
        value.to_string()
    }

    #[test]
    fn a_row_missing_a_required_field_is_an_error_and_never_an_empty_value() {
        let note = r#"{"id":"a","title":"t","content":"x","isPinned":false,"isPublic":false,"isDeleted":false,"createdAt":"c","updatedAt":"u"}"#;
        serde_json::from_str::<SyncNoteWire>(note).expect("the whole row parses");
        for field in ["id", "content", "isDeleted", "createdAt", "updatedAt"] {
            let error = serde_json::from_str::<SyncNoteWire>(&without(note, field)).expect_err(field);
            assert!(error.to_string().contains(&format!("missing field `{field}`")), "{error}");
        }
        for field in ["title", "isPinned", "isPublic"] {
            serde_json::from_str::<SyncNoteWire>(&without(note, field)).expect(field);
        }
        // `null` is not a text either.
        assert!(serde_json::from_str::<SyncNoteWire>(&note.replace(r#""x""#, "null")).is_err());

        let file = r#"{"id":"f","name":"a.png","mimeType":"image/png","sizeBytes":3,"url":"http://h/api/files/f/content","thumbnailUrl":null,"isPinned":false,"isDeleted":false,"createdAt":"c","updatedAt":"u"}"#;
        serde_json::from_str::<SyncFilePullWire>(file).expect("the whole row parses");
        for field in ["id", "name", "mimeType", "sizeBytes", "url", "isDeleted", "createdAt", "updatedAt"] {
            assert!(serde_json::from_str::<SyncFilePullWire>(&without(file, field)).is_err(), "{field}");
        }

        // An answer that is not a pull at all is not an empty delta.
        let pull = r#"{"cursor":"4","serverTime":"t","notes":[],"files":[]}"#;
        serde_json::from_str::<PullResponse>(pull).expect("the whole answer parses");
        for field in ["notes", "files"] {
            assert!(serde_json::from_str::<PullResponse>(&without(pull, field)).is_err(), "{field}");
        }
    }
}
