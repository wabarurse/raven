//! raven desktop shell (Tauri). The Rust side owns the native half: the
//! on-device SQLite mirror, the blob cache and its
//! `twozero-blob://` scheme, PDF export, saving attachments, `twozero://` deep links, the
//! Anthropic API key + call behind ✦ Refine, and the headless test mode. Everything else is
//! the Svelte renderer in `../src`.

mod blobs;
mod db;
mod deep_link;
mod files;
mod headless;
mod pdf;
mod refine;

use deep_link::DeepLink;
use serde::Serialize;
use std::path::PathBuf;
use std::sync::Mutex;
use tauri::{AppHandle, Emitter, Manager};

/// A deep link that arrived before the renderer subscribed (cold start). The
/// renderer drains it once on mount through `deep_link_consume_pending`.
#[derive(Default)]
struct PendingDeepLink(Mutex<Option<DeepLink>>);

#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
struct AppConfig {
    /// Loopback API override for automated runs (RAVEN_TEST_API_URL).
    test_api_base_url: Option<String>,
    headless: bool,
    /// `--self-test`: the renderer checks the native bridge end to end
    /// (SQLite, raw-byte blobs, the blob scheme) and reports back.
    self_test: bool,
}

struct Config(AppConfig);

fn env_flag(name: &str) -> Option<String> {
    std::env::var(name).ok()
}

/// Only loopback http(s) origins are honoured.
fn loopback_origin(requested: &str) -> String {
    match tauri::Url::parse(requested) {
        Ok(url) if matches!(url.scheme(), "http" | "https") && matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")) => {
            url.origin().ascii_serialization()
        }
        _ => "http://localhost:8080".into(),
    }
}

/// The API override a run gets, if any. Only headless runs with their own
/// data dir (`RAVEN_USER_DATA_DIR`) are automated enough to be redirected, and
/// only ever to loopback:
///  - a print / headless run is always pinned (RAVEN_TEST_API_URL, else
///    VITE_API_URL if loopback, else the local backend) — it must never sync
///    anywhere real;
///  - `--self-test` never syncs and checks that its server answers, so by
///    default it keeps the one baked into the build (the installed app's
///    reachability check), but an explicit RAVEN_TEST_API_URL pins it too,
///    which is how the e2e suite keeps the self-test off production.
fn test_api_override(headless: bool, self_test: bool, user_data_dir: Option<&str>, test_api_url: Option<&str>, vite_api_url: Option<&str>) -> Option<String> {
    if !headless || user_data_dir.is_none() {
        return None;
    }
    if self_test {
        return test_api_url.map(loopback_origin);
    }
    Some(loopback_origin(test_api_url.or(vite_api_url).unwrap_or("http://localhost:8080")))
}

fn handle_deep_link(app: &AppHandle, url: &str) {
    let Some(link) = deep_link::parse(url) else {
        eprintln!("[main] ignoring unrecognised deep link {url}");
        return;
    };
    focus_main_window(app);
    *app.state::<PendingDeepLink>().0.lock().unwrap() = Some(link.clone());
    let _ = app.emit("deep-link", link);
}

/// Bring the existing window forward (the user just came back from the
/// browser). Headless runs stay off-screen.
fn focus_main_window(app: &AppHandle) {
    if app.state::<Config>().0.headless {
        return;
    }
    if let Some(window) = app.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

#[tauri::command]
fn deep_link_consume_pending(state: tauri::State<'_, PendingDeepLink>) -> Option<DeepLink> {
    state.0.lock().unwrap().take()
}

/// The renderer's `--self-test` verdict: print it and exit (0 = all passed).
#[tauri::command]
fn self_test_report(app: AppHandle, report: serde_json::Value) {
    let ok = report.get("ok").and_then(|v| v.as_bool()).unwrap_or(false);
    println!("[self-test] {report}");
    app.exit(if ok { 0 } else { 1 });
}

#[tauri::command]
fn app_config(state: tauri::State<'_, Config>) -> AppConfig {
    state.0.clone()
}

/// `--print-pdf <input.html> <output.pdf>`: render one HTML file through the
/// same hidden-webview print path as "Export PDF" and exit (0 on success).
/// Used by the e2e suite, which cannot click a native save dialog.
fn print_args(args: &[String]) -> Option<(PathBuf, PathBuf)> {
    let at = args.iter().position(|a| a == "--print-pdf")?;
    Some((PathBuf::from(args.get(at + 1)?), PathBuf::from(args.get(at + 2)?)))
}

fn data_dir(app: &AppHandle) -> PathBuf {
    // Test hook (e2e): point the SQLite mirror + blob cache at a throwaway dir.
    match env_flag("RAVEN_USER_DATA_DIR") {
        Some(dir) if !dir.is_empty() => PathBuf::from(dir),
        _ => app.path().app_data_dir().expect("no app data dir"),
    }
}

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    let args: Vec<String> = std::env::args().collect();
    let print_job = print_args(&args);
    let self_test = args.iter().any(|a| a == "--self-test");
    let headless = print_job.is_some() || self_test || headless::resolve(env_flag("RAVEN_HEADLESS").as_deref());
    let is_dev = env_flag("IS_DEV").as_deref() == Some("true");
    let test_api_base_url = test_api_override(
        headless,
        self_test,
        env_flag("RAVEN_USER_DATA_DIR").as_deref(),
        env_flag("RAVEN_TEST_API_URL").as_deref(),
        env_flag("VITE_API_URL").as_deref(),
    );

    let mut builder = tauri::Builder::default();
    // One running instance: a second launch (Windows/Linux deep link) forwards
    // its argv here and quits. Headless runs never claim it, so a test cannot
    // hijack the user's running app.
    if !headless {
        builder = builder.plugin(tauri_plugin_single_instance::init(|app, argv, _cwd| match deep_link::find_arg(&argv) {
            Some(url) => handle_deep_link(app, &url),
            None => focus_main_window(app),
        }));
    }
    builder
        .plugin(tauri_plugin_deep_link::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .manage(Config(AppConfig { test_api_base_url, headless, self_test }))
        .manage(PendingDeepLink::default())
        .manage(pdf::PrintJobs::default())
        .register_uri_scheme_protocol(blobs::SCHEME, |ctx, request| blobs::serve(&ctx.app_handle().state::<blobs::Blobs>(), request.uri().path()))
        .register_uri_scheme_protocol(pdf::SCHEME, |ctx, request| ctx.app_handle().state::<pdf::PrintJobs>().serve(request.uri().path()))
        .setup(move |app| {
            let dir = data_dir(app.handle());
            std::fs::create_dir_all(&dir)?;
            let conn = db::open(&dir.join(db::file_name(is_dev)))?;
            app.manage(db::Db(Mutex::new(conn)));
            app.manage(blobs::Blobs { root: dir.join(blobs::dir_name(is_dev)) });
            app.manage(refine::Refine::new(&dir));

            #[cfg(target_os = "macos")]
            if headless {
                app.set_activation_policy(tauri::ActivationPolicy::Accessory);
            }

            if let Some((input, output)) = print_job.clone() {
                let handle = app.handle().clone();
                tauri::async_runtime::spawn(async move {
                    let result = match std::fs::read_to_string(&input) {
                        Ok(html) => pdf::render(&handle, html, &output).await,
                        Err(e) => Err(format!("{}: {e}", input.display())),
                    };
                    if let Err(e) = &result {
                        eprintln!("[print-pdf] {e}");
                    }
                    handle.exit(if result.is_ok() { 0 } else { 1 });
                });
            }

            if !headless {
                use tauri_plugin_deep_link::DeepLinkExt;
                // Packaged macOS builds get the scheme from Info.plist; dev and
                // Windows/Linux builds register it at runtime.
                #[cfg(any(windows, target_os = "linux"))]
                let _ = app.deep_link().register_all();
                let handle = app.handle().clone();
                app.deep_link().on_open_url(move |event| {
                    for url in event.urls() {
                        handle_deep_link(&handle, url.as_str());
                    }
                });
                if let Ok(Some(urls)) = app.deep_link().get_current() {
                    if let Some(link) = urls.iter().find_map(|u| deep_link::parse(u.as_str())) {
                        *app.state::<PendingDeepLink>().0.lock().unwrap() = Some(link);
                    }
                }
                if let Some(window) = app.get_webview_window("main") {
                    window.show()?;
                }
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            app_config,
            self_test_report,
            deep_link_consume_pending,
            db::db_all,
            db::db_get,
            db::db_run,
            db::db_batch,
            db::db_exec_script,
            blobs::blob_has,
            blobs::blob_write_bytes,
            blobs::blob_read_bytes,
            blobs::blob_download_from_url,
            blobs::blob_upload_to,
            blobs::blob_remove,
            pdf::pdf_export_note,
            files::file_save_as,
            refine::refine_has_key,
            refine::refine_set_key,
            refine::refine_clear_key,
            refine::refine_check_key,
            refine::refine_complete,
            refine::refine_cancel,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}

#[cfg(test)]
mod tests {
    use super::{loopback_origin, print_args, test_api_override};
    use std::path::PathBuf;

    #[test]
    fn print_mode_reads_its_two_paths() {
        let args = |v: &[&str]| v.iter().map(|s| s.to_string()).collect::<Vec<_>>();
        assert_eq!(print_args(&args(&["app", "--print-pdf", "a.html", "b.pdf"])), Some((PathBuf::from("a.html"), PathBuf::from("b.pdf"))));
        assert_eq!(print_args(&args(&["app", "--print-pdf", "a.html"])), None);
        assert_eq!(print_args(&args(&["app"])), None);
    }

    #[test]
    fn only_loopback_api_overrides_are_honoured() {
        assert_eq!(loopback_origin("http://127.0.0.1:4321/api"), "http://127.0.0.1:4321");
        assert_eq!(loopback_origin("https://example.com"), "http://localhost:8080");
        assert_eq!(loopback_origin("file:///etc"), "http://localhost:8080");
        assert_eq!(loopback_origin("nonsense"), "http://localhost:8080");
    }

    #[test]
    fn automated_runs_are_pinned_to_loopback_and_the_self_test_only_on_request() {
        let dir = Some("/tmp/x");
        let local = Some("http://127.0.0.1:4321");
        // A window for a human is never redirected, nor is a headless run without its own data dir.
        assert_eq!(test_api_override(false, false, dir, local, None), None);
        assert_eq!(test_api_override(true, false, None, local, None), None);
        // Print / headless runs: always pinned, never to a real host.
        assert_eq!(test_api_override(true, false, dir, local, None), Some("http://127.0.0.1:4321".into()));
        assert_eq!(test_api_override(true, false, dir, None, Some("http://localhost:9000")), Some("http://localhost:9000".into()));
        assert_eq!(test_api_override(true, false, dir, None, Some("https://twozero-api.wq0x2e82a.com")), Some("http://localhost:8080".into()));
        assert_eq!(test_api_override(true, false, dir, None, None), Some("http://localhost:8080".into()));
        // Self-test: the build's server unless RAVEN_TEST_API_URL pins a loopback one (the e2e suite does).
        assert_eq!(test_api_override(true, true, dir, None, Some("https://twozero-api.wq0x2e82a.com")), None);
        assert_eq!(test_api_override(true, true, dir, local, None), Some("http://127.0.0.1:4321".into()));
        assert_eq!(test_api_override(true, true, dir, Some("https://example.com"), None), Some("http://localhost:8080".into()));
    }
}
