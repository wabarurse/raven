//! Local blob cache for file bytes, mirroring the server's MinIO key layout
//! (`files/{id}/original.ext`, `files/{id}/thumbnail.png`) under the app data
//! dir. The renderer reaches it over IPC, and
//! the privileged `twozero-blob://` scheme serves cached bytes to `<img>` /
//! `fetch` so embeds render offline.

use percent_encoding::percent_decode_str;
use std::collections::HashMap;
use std::path::{Component, Path, PathBuf};
use tauri::http::{header, Response, StatusCode};
use tauri::ipc::{InvokeBody, Request};

pub const SCHEME: &str = "twozero-blob";
/// Header carrying the blob's relative path on the raw-bytes write command.
pub const REL_HEADER: &str = "x-blob-rel";

pub struct Blobs {
    pub root: PathBuf,
}

/// `blobs-dev` under `IS_DEV=true`, matching the database's dev isolation.
pub fn dir_name(is_dev: bool) -> &'static str {
    if is_dev {
        "blobs-dev"
    } else {
        "blobs"
    }
}

impl Blobs {
    /// Resolve a caller-supplied relative path strictly inside the root:
    /// `..`, absolute and drive components are dropped, never followed.
    pub fn path(&self, rel: &str) -> PathBuf {
        let mut out = self.root.clone();
        for part in Path::new(rel).components() {
            if let Component::Normal(p) = part {
                out.push(p);
            }
        }
        out
    }

    pub fn has(&self, rel: &str) -> bool {
        self.path(rel).is_file()
    }

    pub fn write(&self, rel: &str, bytes: &[u8]) -> std::io::Result<()> {
        let p = self.path(rel);
        if let Some(parent) = p.parent() {
            std::fs::create_dir_all(parent)?;
        }
        std::fs::write(p, bytes)
    }

    pub fn read(&self, rel: &str) -> Option<Vec<u8>> {
        std::fs::read(self.path(rel)).ok()
    }

    pub fn remove(&self, rel: &str) {
        let _ = std::fs::remove_file(self.path(rel)); // already gone — fine
    }
}

/// `twozero-blob://local/files/a%20b/original.png` → `files/a b/original.png`.
pub fn rel_from_uri_path(path: &str) -> String {
    percent_decode_str(path.trim_start_matches('/')).decode_utf8_lossy().into_owned()
}

pub fn mime_for(path: &Path) -> &'static str {
    match path.extension().and_then(|e| e.to_str()).map(|e| e.to_ascii_lowercase()).as_deref() {
        Some("png") => "image/png",
        Some("jpg" | "jpeg") => "image/jpeg",
        Some("gif") => "image/gif",
        Some("webp") => "image/webp",
        Some("svg") => "image/svg+xml",
        Some("avif") => "image/avif",
        Some("pdf") => "application/pdf",
        _ => "application/octet-stream",
    }
}

/// Serve a cached blob to the webview. CORS is open because the page's own
/// origin (tauri://localhost) differs from the blob scheme's.
pub fn serve(blobs: &Blobs, uri_path: &str) -> Response<Vec<u8>> {
    let path = blobs.path(&rel_from_uri_path(uri_path));
    let builder = Response::builder().header(header::ACCESS_CONTROL_ALLOW_ORIGIN, "*");
    match std::fs::read(&path) {
        Ok(bytes) => builder
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, mime_for(&path))
            .body(bytes)
            .unwrap(),
        Err(_) => builder.status(StatusCode::NOT_FOUND).body(Vec::new()).unwrap(),
    }
}

fn http() -> reqwest::Client {
    reqwest::Client::new()
}

/// Extra request headers from the renderer — the api token for our own API
/// (`Authorization: Bearer …`); the renderer decides per URL, this side sends
/// them verbatim.
fn with_headers(mut req: reqwest::RequestBuilder, headers: Option<HashMap<String, String>>) -> reqwest::RequestBuilder {
    for (name, value) in headers.unwrap_or_default() {
        req = req.header(name, value);
    }
    req
}

#[tauri::command]
pub async fn blob_has(state: tauri::State<'_, Blobs>, rel: String) -> Result<bool, String> {
    Ok(state.has(&rel))
}

/// Raw-bytes IPC: the body is the file, the path travels in `x-blob-rel`.
#[tauri::command]
pub async fn blob_write_bytes(state: tauri::State<'_, Blobs>, request: Request<'_>) -> Result<(), String> {
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err("blob_write_bytes expects a raw byte body".into());
    };
    let rel = request
        .headers()
        .get(REL_HEADER)
        .and_then(|v| v.to_str().ok())
        .map(rel_from_uri_path)
        .ok_or("missing x-blob-rel header")?;
    state.write(&rel, bytes).map_err(|e| e.to_string())
}

/// Returns the bytes as a raw ArrayBuffer; errors when the blob is missing
/// (the renderer maps that to `null`).
#[tauri::command]
pub async fn blob_read_bytes(state: tauri::State<'_, Blobs>, rel: String) -> Result<tauri::ipc::Response, String> {
    state.read(&rel).map(tauri::ipc::Response::new).ok_or_else(|| format!("blob not found: {rel}"))
}

#[tauri::command]
pub async fn blob_download_from_url(
    state: tauri::State<'_, Blobs>,
    url: String,
    rel: String,
    headers: Option<HashMap<String, String>>,
) -> Result<(), String> {
    let res = with_headers(http().get(&url), headers).send().await.map_err(|e| e.to_string())?;
    if !res.status().is_success() {
        return Err(format!("blob download failed ({}): {url}", res.status().as_u16()));
    }
    let bytes = res.bytes().await.map_err(|e| e.to_string())?;
    state.write(&rel, &bytes).map_err(|e| e.to_string())
}

#[tauri::command]
pub async fn blob_upload_to(
    state: tauri::State<'_, Blobs>,
    url: String,
    rel: String,
    content_type: String,
    headers: Option<HashMap<String, String>>,
) -> Result<(), String> {
    let Some(bytes) = state.read(&rel) else {
        return Ok(()); // row says dirty but blob vanished — nothing to upload
    };
    let ct = if content_type.is_empty() { "application/octet-stream".to_string() } else { content_type };
    let res = with_headers(http().put(&url).header(header::CONTENT_TYPE, ct), headers)
        .body(bytes)
        .send()
        .await
        .map_err(|e| e.to_string())?;
    if !res.status().is_success() {
        return Err(format!("blob upload failed ({}): {url}", res.status().as_u16()));
    }
    Ok(())
}

#[tauri::command]
pub async fn blob_remove(state: tauri::State<'_, Blobs>, rel: String) -> Result<(), String> {
    state.remove(&rel);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn store() -> (tempfile::TempDir, Blobs) {
        let dir = tempfile::tempdir().unwrap();
        let blobs = Blobs { root: dir.path().join(dir_name(true)) };
        (dir, blobs)
    }

    /// The renderer's api token (and nothing else) reaches the wire on blob transfers.
    #[test]
    fn with_headers_sends_the_renderer_headers_verbatim() {
        let mut headers = HashMap::new();
        headers.insert("Authorization".to_string(), "Bearer s3cret".to_string());
        let req = with_headers(http().put("http://127.0.0.1:9/api/sync/files/x/blob"), Some(headers)).build().unwrap();
        assert_eq!(req.headers().get("authorization").unwrap(), "Bearer s3cret");
        let bare = with_headers(http().get("http://127.0.0.1:9/api/files/x/content"), None).build().unwrap();
        assert!(bare.headers().get("authorization").is_none());
        let empty = with_headers(http().get("http://127.0.0.1:9/x"), Some(HashMap::new())).build().unwrap();
        assert!(empty.headers().get("authorization").is_none());
    }

    #[test]
    fn paths_never_escape_the_root() {
        let (_dir, blobs) = store();
        assert_eq!(blobs.path("../../etc/passwd"), blobs.root.join("etc/passwd"));
        assert_eq!(blobs.path("/abs/x.png"), blobs.root.join("abs/x.png"));
        assert_eq!(blobs.path("files/a/./original.png"), blobs.root.join("files/a/original.png"));
    }

    #[test]
    fn write_read_has_remove_roundtrip() {
        let (_dir, blobs) = store();
        assert!(!blobs.has("files/1/original.png"));
        blobs.write("files/1/original.png", b"png").unwrap();
        assert!(blobs.has("files/1/original.png"));
        assert_eq!(blobs.read("files/1/original.png").as_deref(), Some(&b"png"[..]));
        blobs.remove("files/1/original.png");
        blobs.remove("files/1/original.png"); // idempotent
        assert!(blobs.read("files/1/original.png").is_none());
    }

    #[test]
    fn scheme_serves_decoded_paths_with_a_mime_type() {
        let (_dir, blobs) = store();
        blobs.write("files/a b/original.pdf", b"%PDF").unwrap();
        let res = serve(&blobs, "/files/a%20b/original.pdf");
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(res.headers()[header::CONTENT_TYPE], "application/pdf");
        assert_eq!(res.body(), b"%PDF");
        assert_eq!(serve(&blobs, "/files/missing.png").status(), StatusCode::NOT_FOUND);
    }
}
