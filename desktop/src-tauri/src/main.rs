// Prevents an extra console window on Windows in release builds.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use dj_core::accounts::Session;
use dj_core::online::Secrets;
use serde_json::Value;
use std::io::Write;
use std::path::PathBuf;
use std::sync::{Arc, Mutex};
use tauri::Manager;

struct State {
    session: Arc<Session>,
    log_path: Option<PathBuf>,
    log_lock: Mutex<()>,
}

impl State {
    /// Local log: command name and error text only. No arguments are logged,
    /// so search text, file paths and API keys typed by the user are not recorded.
    fn log(&self, line: &str) {
        let Some(p) = &self.log_path else { return };
        let _g = self.log_lock.lock();
        if let Ok(mut f) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(p)
        {
            let _ = writeln!(f, "{} {}", dj_core::db::now_ms(), line);
        }
    }
}

/// API keys live in Windows Credential Manager (never in the catalogue,
/// logs or source). They are never sent back to the UI.
struct CredentialStore;
impl CredentialStore {
    fn entry(service: &str) -> Result<keyring::Entry, String> {
        // The same Credential Manager entries as DJ Assistant 1.x and 2.x
        // ("<service>.DJ Assistant"), so saved API keys carry over.
        keyring::Entry::new("DJ Assistant", service).map_err(|e| e.to_string())
    }
}
impl Secrets for CredentialStore {
    fn get(&self, service: &str) -> Option<String> {
        Self::entry(service).ok()?.get_password().ok()
    }
    fn set(&self, service: &str, value: &str) -> Result<(), String> {
        Self::entry(service)?
            .set_password(value)
            .map_err(|e| e.to_string())
    }
    fn delete(&self, service: &str) -> Result<(), String> {
        match Self::entry(service)?.delete_credential() {
            Ok(()) | Err(keyring::Error::NoEntry) => Ok(()),
            Err(e) => Err(e.to_string()),
        }
    }
}

/// Single entry point for the UI. All commands are implemented (and tested)
/// in dj-core; nothing here reads or writes music files directly.
#[tauri::command]
async fn api(state: tauri::State<'_, State>, cmd: String, args: Value) -> Result<Value, String> {
    let st = state.inner();
    let session = st.session.clone();
    let c = cmd.clone();
    // Run on a blocking worker so the UI thread never waits on the database.
    let res = tauri::async_runtime::spawn_blocking(move || session.dispatch(&c, args))
        .await
        .map_err(|e| format!("internal error: {e}"))?;
    res.map_err(|e| {
        st.log(&format!("command {cmd} failed: {e}"));
        e.to_string()
    })
}

/// App updates: the same signed `latest.json` channel and signing key as
/// DJ Assistant 1.x and 2.x. Only checked when the DJ asks (Settings → About);
/// the request carries nothing but the app version.
#[tauri::command]
async fn update_check(app: tauri::AppHandle) -> Result<Value, String> {
    use tauri_plugin_updater::UpdaterExt;
    let up = app.updater().map_err(|e| e.to_string())?;
    match up.check().await.map_err(|e| e.to_string())? {
        Some(u) => Ok(
            serde_json::json!({"available": true, "version": u.version, "current": u.current_version, "notes": u.body}),
        ),
        None => Ok(
            serde_json::json!({"available": false, "current": app.package_info().version.to_string()}),
        ),
    }
}

/// Download the update, check its signature, and run its installer (which
/// closes this app, updates in place and keeps the DJ's data).
#[tauri::command]
async fn update_install(
    app: tauri::AppHandle,
    state: tauri::State<'_, State>,
) -> Result<(), String> {
    use tauri_plugin_updater::UpdaterExt;
    let up = app.updater().map_err(|e| e.to_string())?;
    let Some(u) = up.check().await.map_err(|e| e.to_string())? else {
        return Err("no update is available".into());
    };
    if let Some(a) = state.session.app() {
        if a.busy() {
            return Err(
                "a scan, analysis or copy is still running; let it finish or cancel it first"
                    .into(),
            );
        }
    }
    state.log(&format!("installing update {}", u.version));
    u.download_and_install(|_, _| {}, || {})
        .await
        .map_err(|e| e.to_string())?;
    app.restart();
}

/// Reveal a catalogued file in Explorer (read-only action).
#[tauri::command]
fn reveal(path: String) -> Result<(), String> {
    let p = PathBuf::from(&path);
    if !p.exists() {
        return Err("file not found (drive offline?)".into());
    }
    tauri_plugin_opener::reveal_item_in_dir(p).map_err(|e| e.to_string())
}

fn worker_command(app: &tauri::App) -> Option<dj_core::worker::WorkerCommand> {
    use dj_core::worker::WorkerCommand;
    if let Ok(src) = std::env::var("DJ_WORKER_SRC") {
        let py = std::env::var("DJ_WORKER_PYTHON").unwrap_or_else(|_| "python".into());
        return Some(WorkerCommand {
            program: py,
            args: vec!["-m".into(), "djworker".into()],
            env: vec![("PYTHONPATH".into(), src)],
            cwd: None,
        });
    }
    let res = app.path().resource_dir().ok()?;
    let dir = res.join("worker").join("djworker");
    let exe = dir.join(if cfg!(windows) {
        "djworker.exe"
    } else {
        "djworker"
    });
    // The worker uses the same bundled FFmpeg as the app's own analysis.
    let env = dj_core::ffmpeg::path()
        .map(|f| vec![("DJ_FFMPEG".to_string(), f.to_string_lossy().into_owned())])
        .unwrap_or_default();
    exe.is_file().then(|| WorkerCommand {
        program: exe.to_string_lossy().into_owned(),
        args: vec![],
        env,
        cwd: Some(dir),
    })
}

/// Bring the main window back (from the tray), un-minimising and focusing it.
fn show_main(app: &tauri::AppHandle) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
}

fn main() {
    tauri::Builder::default()
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .setup(|app| {
            // %APPDATA%\com.deejaykyle.djassistant is DJ Assistant 2.x's data
            // folder (same app identity: this version updates 2.x in place).
            // This version keeps its own catalogues in a "v3" folder inside it
            // and only ever reads the 2.x files, so 2.x data stays intact.
            let app_dir = app.path().app_data_dir().expect("app data dir");
            let data_dir = app_dir.join("v3");
            std::fs::create_dir_all(&data_dir)?;
            let log_dir = app.path().app_log_dir().ok();
            let log_path = log_dir.and_then(|d| {
                std::fs::create_dir_all(&d)
                    .ok()
                    .map(|_| d.join("dj-assistant.log"))
            });
            // Local accounts, each with its own catalogue; no sign-in.
            let session = Session::open(
                &data_dir,
                Arc::new(dj_online::Http::new()),
                Arc::new(CredentialStore),
            )
            .map_err(|e| {
                format!(
                    "could not open the catalogue in {}: {e}",
                    data_dir.display()
                )
            })?;
            // Updating from 2.x: the first start brings every 2.x account over
            // (verified copies, settings kept) and opens the one last used.
            let takeover = dj_core::migrate2x::take_over(&session, &app_dir);
            // The analysis worker: bundled next to the app (PyInstaller build in
            // resources/worker), or Python + the source tree when DJ_WORKER_SRC is
            // set (development). Without it the app works and says what is off.
            if let Ok(res) = app.path().resource_dir() {
                // LGPL FFmpeg bundled by the installer: decodes Opus and
                // anything else the built-in decoders can't read.
                dj_core::ffmpeg::set_bundled(&res.join("ffmpeg").join(if cfg!(windows) {
                    "ffmpeg.exe"
                } else {
                    "ffmpeg"
                }));
            }
            session.set_worker(worker_command(app));
            let state = State {
                session: Arc::new(session),
                log_path,
                log_lock: Mutex::new(()),
            };
            state.log(&format!("started v{}", dj_core::api::APP_VERSION));
            match takeover {
                Ok(Some(r)) => state.log(&format!(
                    "took over the 2.x library: ok={} accounts={}",
                    r["ok"],
                    r["accounts"].as_array().map(|a| a.len()).unwrap_or(0)
                )),
                Ok(None) => {}
                Err(e) => state.log(&format!("could not take over the 2.x library: {e}")),
            }
            // Online checks that waited for a connection run once it is back:
            // a quick check every two minutes while any are queued.
            {
                let session = state.session.clone();
                std::thread::Builder::new()
                    .name("dj-online-retry".into())
                    .spawn(move || loop {
                        std::thread::sleep(std::time::Duration::from_secs(120));
                        if let Some(a) = session.app() {
                            let _ = a.retry_online_queue();
                        }
                    })
                    .ok();
            }
            app.manage(state);
            // Taskbar: give the window the app icon explicitly (the frameless
            // window otherwise relies on the exe resource alone).
            if let (Some(win), Some(icon)) =
                (app.get_webview_window("main"), app.default_window_icon())
            {
                let _ = win.set_icon(icon.clone());
                let _ = win.set_skip_taskbar(false);
            }
            // System tray: the DJ Assistant icon stays next to the clock with Show / Quit.
            {
                use tauri::menu::{Menu, MenuItem, PredefinedMenuItem};
                use tauri::tray::{MouseButton, MouseButtonState, TrayIconBuilder, TrayIconEvent};
                let show = MenuItem::with_id(app, "show", "Show DJ Assistant", true, None::<&str>)?;
                let sep = PredefinedMenuItem::separator(app)?;
                let quit = MenuItem::with_id(app, "quit", "Quit DJ Assistant", true, None::<&str>)?;
                let menu = Menu::with_items(app, &[&show, &sep, &quit])?;
                let mut tray = TrayIconBuilder::with_id("main-tray")
                    .tooltip("DJ Assistant")
                    .menu(&menu)
                    .show_menu_on_left_click(false)
                    .on_menu_event(|app, event| match event.id.as_ref() {
                        "show" => show_main(app),
                        "quit" => app.exit(0),
                        _ => {}
                    })
                    .on_tray_icon_event(|tray, event| {
                        if let TrayIconEvent::Click {
                            button: MouseButton::Left,
                            button_state: MouseButtonState::Up,
                            ..
                        } = event
                        {
                            show_main(tray.app_handle());
                        }
                    });
                if let Some(icon) = app.default_window_icon() {
                    tray = tray.icon(icon.clone());
                }
                tray.build(app)?;
            }
            Ok(())
        })
        // Previews: `track://localhost/<id>` streams a catalogued track (read-only,
        // range requests). Only tracks in the open account's catalogue resolve.
        .register_asynchronous_uri_scheme_protocol("track", |ctx, req, responder| {
            let session = ctx.app_handle().state::<State>().session.clone();
            let id: Option<i64> = req.uri().path().trim_matches('/').parse().ok();
            let range = req
                .headers()
                .get("range")
                .and_then(|v| v.to_str().ok())
                .map(|s| s.to_string());
            std::thread::spawn(move || {
                let path = id.and_then(|id| session.app()?.playable_path(id));
                // The waveform and comparison players fetch() tracks cross-origin on
                // Windows (tauri.localhost → track.localhost): allow that read.
                let cors = |mut b: tauri::http::response::Builder| {
                    for (k, v) in dj_core::media::STREAM_CORS {
                        b = b.header(k, v);
                    }
                    b
                };
                let resp = match path.map(|p| dj_core::media::serve(&p, range.as_deref())) {
                    Some(Ok(piece)) => {
                        let mut b = cors(tauri::http::Response::builder().status(piece.status));
                        for (k, v) in piece.headers {
                            b = b.header(k, v);
                        }
                        b.body(piece.body)
                    }
                    _ => cors(tauri::http::Response::builder().status(404)).body(Vec::new()),
                };
                responder.respond(resp.unwrap_or_else(|_| tauri::http::Response::new(Vec::new())));
            });
        })
        // Cover art: `art://localhost/<id>` returns a catalogued track's embedded picture.
        .register_asynchronous_uri_scheme_protocol("art", |ctx, req, responder| {
            let session = ctx.app_handle().state::<State>().session.clone();
            let id: Option<i64> = req.uri().path().trim_matches('/').parse().ok();
            std::thread::spawn(move || {
                let pic = id
                    .and_then(|id| session.app()?.playable_path(id))
                    .and_then(|p| dj_core::media::artwork(&p));
                let resp = match pic {
                    Some((mime, bytes)) => tauri::http::Response::builder()
                        .status(200)
                        .header("Content-Type", mime)
                        .header("Cache-Control", "max-age=600")
                        .body(bytes),
                    None => tauri::http::Response::builder()
                        .status(404)
                        .body(Vec::new()),
                };
                responder.respond(resp.unwrap_or_else(|_| tauri::http::Response::new(Vec::new())));
            });
        })
        .invoke_handler(tauri::generate_handler![
            api,
            reveal,
            update_check,
            update_install
        ])
        .run(tauri::generate_context!())
        .expect("error while running DJ Assistant");
}
