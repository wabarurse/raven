//! The server-held data the desktop reads through `apiFetch` (phase 9): handwritten notes
//! (`/api/hnotes`, view-only — the iPad is the single writer), the links of the link picker
//! (`/api/links`). Ports of the queries and mutations of `shared/ui/src/lib/data.svelte.ts`.
//!
//! Every call is an [`ApiClient`] call: the guarded client, the bearer token on our own origin
//! only, a 401 as [`ApiError::TokenRejected`]. Nothing here opens a socket of its own.

use serde::{Deserialize, Serialize};

use crate::api::{ApiClient, ApiError, encode_uri_component};
use reqwest::Method;

/// `HnoteLayout`: a stack of US-Letter pages, or one canvas that grows as you write.
pub const LAYOUT_INFINITE: &str = "infinite";

fn pages_layout() -> String {
    "pages".to_owned()
}

/// A handwritten note (`Hnote` in `data.svelte.ts`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Hnote {
    pub id: String,
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub preview_url: Option<String>,
    #[serde(default)]
    pub is_pinned: bool,
    #[serde(default = "pages_layout")]
    pub layout: String,
    pub created_at: String,
    pub updated_at: String,
}

impl Hnote {
    /// The label every list shows (`h.title ?? 'untitled'`).
    pub fn label(&self) -> &str {
        self.title.as_deref().unwrap_or("untitled")
    }

    pub fn is_infinite(&self) -> bool {
        self.layout == LAYOUT_INFINITE
    }
}

/// One page of a handwritten note (`HnotePage`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HnotePage {
    pub id: String,
    pub hnote_id: String,
    pub position: i64,
    #[serde(default)]
    pub preview_url: Option<String>,
    #[serde(default)]
    pub drawing_url: Option<String>,
    #[serde(default)]
    pub background_url: Option<String>,
    #[serde(default)]
    pub template: String,
    pub created_at: String,
    pub updated_at: String,
}

impl HnotePage {
    /// What the pane shows: the preview, else the page's background (`PagePreview`'s `url`).
    pub fn shown_url(&self) -> Option<&str> {
        self.preview_url.as_deref().or(self.background_url.as_deref())
    }
}

/// An authored link between two entities (`Link` in `types.ts`).
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Link {
    pub id: String,
    pub entity_a_type: String,
    pub entity_a_id: String,
    pub entity_b_type: String,
    pub entity_b_id: String,
    #[serde(default)]
    pub created_at: String,
}

impl Link {
    /// The end of the link that is not `(kind, id)` (`other` in `LinkPicker.svelte`).
    pub fn other(&self, id: &str) -> (&str, &str) {
        if self.entity_a_id == id {
            (&self.entity_b_type, &self.entity_b_id)
        } else {
            (&self.entity_a_type, &self.entity_a_id)
        }
    }
}

/// `LinkBody`: what `POST /api/links` takes.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinkBody {
    pub entity_a_type: String,
    pub entity_a_id: String,
    pub entity_b_type: String,
    pub entity_b_id: String,
}

#[derive(Deserialize)]
struct Deleted {}

impl ApiClient {
    /// `GET /api/hnotes` (`useHnotes`).
    pub async fn list_hnotes(&self) -> Result<Vec<Hnote>, ApiError> {
        self.fetch(Method::GET, "/api/hnotes", None).await
    }

    /// `GET /api/hnotes/{id}` (`useHnote`).
    pub async fn get_hnote(&self, id: &str) -> Result<Hnote, ApiError> {
        self.fetch(Method::GET, &format!("/api/hnotes/{}", encode_uri_component(id)), None).await
    }

    /// `GET /api/hnotes/{id}/pages` (`useHnotePages`), in position order.
    pub async fn hnote_pages(&self, id: &str) -> Result<Vec<HnotePage>, ApiError> {
        let path = format!("/api/hnotes/{}/pages", encode_uri_component(id));
        let mut pages: Vec<HnotePage> = self.fetch(Method::GET, &path, None).await?;
        pages.sort_by_key(|page| page.position);
        Ok(pages)
    }

    /// `PATCH /api/hnotes/{id}` with `is_pinned` (`bookmarkHnote`): library metadata is
    /// editable here; the ink stays the iPad's.
    pub async fn bookmark_hnote(&self, id: &str, bookmarked: bool) -> Result<Hnote, ApiError> {
        let path = format!("/api/hnotes/{}", encode_uri_component(id));
        let body = serde_json::json!({ "is_pinned": bookmarked }).to_string();
        self.fetch(Method::PATCH, &path, Some(body)).await
    }

    /// The bytes of a page preview at `url` (`fetchApiImage`). The token goes only to our own
    /// origin ([`ApiClient::auth_for`]); any other address is fetched plainly, still through the
    /// guard.
    pub async fn hnote_image(&self, url: &str) -> Result<Vec<u8>, ApiError> {
        self.download(url).await
    }

    /// `GET /api/links` (`useLinks`).
    pub async fn list_links(&self) -> Result<Vec<Link>, ApiError> {
        self.fetch(Method::GET, "/api/links", None).await
    }

    /// `GET /api/links?entity_type=…&entity_id=…` (`useLinksForEntity`).
    pub async fn links_for(&self, kind: &str, id: &str) -> Result<Vec<Link>, ApiError> {
        let path = format!(
            "/api/links?entity_type={}&entity_id={}",
            encode_uri_component(kind),
            encode_uri_component(id)
        );
        self.fetch(Method::GET, &path, None).await
    }

    /// `POST /api/links` (`createLink`).
    pub async fn create_link(&self, body: &LinkBody) -> Result<Link, ApiError> {
        let body = serde_json::to_string(body)
            .map_err(|error| ApiError::Decode { url: "/api/links".to_owned(), message: error.to_string() })?;
        self.fetch(Method::POST, "/api/links", Some(body)).await
    }

    /// `DELETE /api/links/{id}` (`deleteLink`).
    pub async fn delete_link(&self, id: &str) -> Result<(), ApiError> {
        let path = format!("/api/links/{}", encode_uri_component(id));
        self.fetch::<Deleted>(Method::DELETE, &path, None).await.map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_link_names_its_other_end() {
        let link = Link {
            id: "l".into(),
            entity_a_type: "hnote".into(),
            entity_a_id: "h".into(),
            entity_b_type: "note".into(),
            entity_b_id: "n".into(),
            created_at: String::new(),
        };
        assert_eq!(link.other("h"), ("note", "n"));
        assert_eq!(link.other("n"), ("hnote", "h"));
    }

    #[test]
    fn a_handwritten_note_without_a_title_is_untitled() {
        let hnote: Hnote = serde_json::from_value(serde_json::json!({
            "id": "a", "title": null, "createdAt": "x", "updatedAt": "y"
        }))
        .expect("parsed");
        assert_eq!(hnote.label(), "untitled");
        assert_eq!(hnote.layout, "pages");
        assert!(!hnote.is_infinite());
    }
}
