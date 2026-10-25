//! Export a note to a PDF file the user picks — port of the Electron `pdf.ts`.
//! The renderer hands over a self-contained HTML document; a hidden webview
//! loads it from the private `twozero-print://` scheme and the platform print
//! system writes it straight to the chosen path as A4 pages. The renderer
//! never touches the disk.

use serde::Serialize;
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use tauri::http::{header, Response, StatusCode};
use tauri::{AppHandle, Manager, Runtime};
use tauri_plugin_dialog::DialogExt;

pub const SCHEME: &str = "twozero-print";

#[derive(Default)]
pub struct PrintJobs {
    html: Mutex<HashMap<String, String>>,
    next: AtomicU64,
}

impl PrintJobs {
    fn add(&self, html: String) -> String {
        let id = format!("job{}", self.next.fetch_add(1, Ordering::Relaxed));
        self.html.lock().unwrap().insert(id.clone(), html);
        id
    }
    fn take(&self, id: &str) {
        self.html.lock().unwrap().remove(id);
    }
    /// Serve `twozero-print://localhost/<id>` to the hidden print webview.
    pub fn serve(&self, uri_path: &str) -> Response<Vec<u8>> {
        match self.html.lock().unwrap().get(uri_path.trim_start_matches('/')) {
            Some(html) => Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, "text/html; charset=utf-8")
                .body(html.clone().into_bytes())
                .unwrap(),
            None => Response::builder().status(StatusCode::NOT_FOUND).body(Vec::new()).unwrap(),
        }
    }
}

#[derive(Debug, Default, Serialize, PartialEq)]
pub struct ExportResult {
    pub ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub canceled: Option<bool>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<String>,
}

#[tauri::command]
pub async fn pdf_export_note<R: Runtime>(app: AppHandle<R>, html: String, default_file_name: String) -> Result<ExportResult, String> {
    let chosen = app
        .dialog()
        .file()
        .set_title("export note as pdf")
        .set_file_name(&default_file_name)
        .add_filter("PDF", &["pdf"])
        .blocking_save_file();
    let Some(chosen) = chosen else {
        return Ok(ExportResult { ok: false, canceled: Some(true), ..Default::default() });
    };
    let path = match chosen.into_path() {
        Ok(p) => p,
        Err(e) => return Ok(ExportResult { ok: false, error: Some(e.to_string()), ..Default::default() }),
    };
    match render(&app, html, &path).await {
        Ok(()) => {
            let _ = tauri_plugin_opener::reveal_item_in_dir(&path);
            Ok(ExportResult { ok: true, path: Some(path.to_string_lossy().into_owned()), ..Default::default() })
        }
        Err(error) => Ok(ExportResult { ok: false, error: Some(error), ..Default::default() }),
    }
}

/// A finished PDF ends with `%%EOF` (possibly followed by a newline).
pub fn is_complete_pdf(bytes: &[u8]) -> bool {
    bytes.starts_with(b"%PDF") && bytes.len() > 64 && bytes[bytes.len().saturating_sub(32)..].windows(5).any(|w| w == b"%%EOF")
}

/// Wait until the print system has finished writing `path`: a complete PDF
/// whose size has stopped changing.
fn wait_for_pdf(path: &Path, timeout: Duration) -> Result<(), String> {
    let started = Instant::now();
    let mut last = 0usize;
    while started.elapsed() < timeout {
        if let Ok(bytes) = std::fs::read(path) {
            if is_complete_pdf(&bytes) && bytes.len() == last {
                return Ok(());
            }
            last = bytes.len();
        }
        std::thread::sleep(Duration::from_millis(150));
    }
    Err("timed out rendering the PDF".into())
}

pub async fn render<R: Runtime>(app: &AppHandle<R>, html: String, path: &Path) -> Result<(), String> {
    let _ = std::fs::remove_file(path); // the poll below must only see the new file
    let jobs = app.state::<PrintJobs>();
    let id = jobs.add(html);
    let result = print_hidden(app, &id, path.to_path_buf()).await;
    jobs.take(&id);
    result
}

#[cfg(target_os = "macos")]
async fn print_hidden<R: Runtime>(app: &AppHandle<R>, id: &str, path: PathBuf) -> Result<(), String> {
    use tauri::webview::PageLoadEvent;
    use tauri::{WebviewUrl, WebviewWindowBuilder};

    let url = tauri::Url::parse(&format!("{SCHEME}://localhost/{id}")).map_err(|e| e.to_string())?;
    let target = path.clone();
    let window = WebviewWindowBuilder::new(app, format!("print-{id}"), WebviewUrl::CustomProtocol(url))
        .visible(false)
        .inner_size(794.0, 1123.0) // A4 at 96 dpi
        .on_page_load(move |webview, payload| {
            if payload.event() != PageLoadEvent::Finished {
                return;
            }
            let target = target.clone();
            let _ = webview.with_webview(move |platform| unsafe { macos::print_to_file(platform.inner(), platform.ns_window(), &target) });
        })
        .build()
        .map_err(|e| e.to_string())?;
    let wait = tauri::async_runtime::spawn_blocking(move || wait_for_pdf(&path, Duration::from_secs(60)));
    let result = wait.await.map_err(|e| e.to_string()).and_then(|r| r);
    let _ = window.destroy();
    result
}

#[cfg(not(target_os = "macos"))]
async fn print_hidden<R: Runtime>(_app: &AppHandle<R>, _id: &str, _path: PathBuf) -> Result<(), String> {
    Err("PDF export is unavailable on this platform".into())
}

#[cfg(target_os = "macos")]
mod macos {
    use objc2::rc::Retained;
    use objc2::runtime::AnyObject;
    use objc2::msg_send;
    use objc2_app_kit::{NSPrintInfo, NSPrintJobSavingURL, NSPrintOperation, NSPrintSaveJob, NSPrintingPaginationMode, NSWindow};
    use objc2_foundation::{NSSize, NSString, NSURL};
    use std::ffi::c_void;
    use std::path::Path;

    /// Drive WKWebView's AppKit print operation with a "save to file" job:
    /// A4 paper, fit-to-width, no panels. Runs on the main thread.
    pub unsafe fn print_to_file(webview: *mut c_void, window: *mut c_void, path: &Path) {
        let webview = &*(webview as *mut AnyObject);
        let shared = NSPrintInfo::sharedPrintInfo();
        let info: Retained<NSPrintInfo> = msg_send![&*shared, copy];
        info.setPaperSize(NSSize::new(595.28, 841.89));
        for margin in [NSPrintInfo::setTopMargin, NSPrintInfo::setBottomMargin, NSPrintInfo::setLeftMargin, NSPrintInfo::setRightMargin] {
            margin(&info, 28.35); // 1 cm, Chromium's default printToPDF margin
        }
        info.setHorizontalPagination(NSPrintingPaginationMode::Fit);
        info.setVerticallyCentered(false);
        info.setJobDisposition(NSPrintSaveJob);
        let url = NSURL::fileURLWithPath(&NSString::from_str(&path.to_string_lossy()));
        let dict = info.dictionary();
        let _: () = msg_send![&*dict, setObject: &*url, forKey: NSPrintJobSavingURL];

        let op: Retained<NSPrintOperation> = msg_send![webview, printOperationWithPrintInfo: &*info];
        op.setShowsPrintPanel(false);
        op.setShowsProgressPanel(false);
        // WKWebView's print view has no size until it is given one; without
        // this every page comes out blank.
        if let Some(view) = op.view() {
            let bounds: objc2_foundation::NSRect = msg_send![webview, bounds];
            view.setFrame(bounds);
        }
        let window = &*(window as *mut NSWindow);
        op.runOperationModalForWindow_delegate_didRunSelector_contextInfo(window, None, None, std::ptr::null_mut());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn recognises_a_finished_pdf() {
        let mut pdf = b"%PDF-1.4\n".to_vec();
        pdf.extend(std::iter::repeat_n(b'x', 100));
        assert!(!is_complete_pdf(&pdf));
        pdf.extend(b"\n%%EOF\n");
        assert!(is_complete_pdf(&pdf));
        assert!(!is_complete_pdf(b"%%EOF"));
    }

    #[test]
    fn jobs_serve_their_html_until_taken() {
        let jobs = PrintJobs::default();
        let id = jobs.add("<p>hi</p>".into());
        let res = jobs.serve(&format!("/{id}"));
        assert_eq!(res.status(), StatusCode::OK);
        assert_eq!(res.body(), b"<p>hi</p>");
        jobs.take(&id);
        assert_eq!(jobs.serve(&format!("/{id}")).status(), StatusCode::NOT_FOUND);
    }

    #[test]
    fn export_result_serializes_like_the_electron_bridge() {
        let canceled = ExportResult { ok: false, canceled: Some(true), ..Default::default() };
        assert_eq!(serde_json::to_value(canceled).unwrap(), serde_json::json!({ "ok": false, "canceled": true }));
    }
}
