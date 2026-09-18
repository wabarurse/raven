//! "Save original" for an attachment: Electron let the renderer trigger a
//! Chromium download (with its save sheet); a webview has no such flow, so the
//! renderer hands the bytes here and the user picks where they go.

use tauri::ipc::{InvokeBody, Request};
use tauri::{AppHandle, Runtime};
use tauri_plugin_dialog::DialogExt;

pub const NAME_HEADER: &str = "x-file-name";

#[derive(Debug, Default, serde::Serialize, PartialEq)]
pub struct SaveResult {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub canceled: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
}

/// Raw-bytes IPC: the body is the file, the suggested name travels
/// percent-encoded in `x-file-name`.
#[tauri::command]
pub async fn file_save_as<R: Runtime>(app: AppHandle<R>, request: Request<'_>) -> Result<SaveResult, String> {
    let InvokeBody::Raw(bytes) = request.body() else {
        return Err("file_save_as expects a raw byte body".into());
    };
    let name = request
        .headers()
        .get(NAME_HEADER)
        .and_then(|v| v.to_str().ok())
        .map(|v| percent_encoding::percent_decode_str(v).decode_utf8_lossy().into_owned())
        .unwrap_or_else(|| "attachment".into());
    let Some(chosen) = app.dialog().file().set_file_name(&name).blocking_save_file() else {
        return Ok(SaveResult { ok: false, canceled: Some(true), ..Default::default() });
    };
    let path = chosen.into_path().map_err(|e| e.to_string())?;
    std::fs::write(&path, bytes).map_err(|e| e.to_string())?;
    Ok(SaveResult { ok: true, path: Some(path.to_string_lossy().into_owned()), ..Default::default() })
}
