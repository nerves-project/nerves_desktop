mod tray;

use serde_json::json;
use std::sync::Mutex;
use tauri::Manager;
use tauri_plugin_dialog::DialogExt;
use tauri_plugin_opener::OpenerExt;

#[derive(Default)]
struct ServerPort(Mutex<Option<u16>>);

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, _args, _cwd| {
            show_main_window(app);
        }))
        .plugin(tauri_plugin_os::init())
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_opener::init())
        .plugin(tauri_plugin_clipboard_manager::init())
        .manage(ServerPort::default())
        .on_window_event(|window, event| {
            // The app lives on in the tray, so closing the window only hides it.
            if let tauri::WindowEvent::CloseRequested { api, .. } = event {
                api.prevent_close();
                let _ = window.hide();
            }
        })
        .setup(|app| {
            let app_handle = app.handle().clone();
            tray::create(&app_handle)?;
            let pubsub = elixirkit::PubSub::listen("tcp://127.0.0.1:0").expect("failed to listen");
            app.manage(pubsub.clone());

            let pubsub_clone = pubsub.clone();
            let app_handle_clone = app_handle.clone();

            // Handle messages from Elixir in a separate task to avoid blocking setup
            tauri::async_runtime::spawn(async move {
                let pubsub_inner = pubsub_clone.clone();

                // Subscription for generic messages
                let app_handle_messages = app_handle_clone.clone();
                let pubsub_messages = pubsub_inner.clone();
                pubsub_inner.subscribe("messages", move |msg| {
                    if let Some(port_bytes) = msg.strip_prefix(b"ready:") {
                        let port: u16 = std::str::from_utf8(port_bytes)
                            .ok()
                            .and_then(|s| s.parse().ok())
                            .expect("invalid port in ready message");

                        // Gather host info once Elixir is ready
                        let os_info = json!({
                            "platform": tauri_plugin_os::platform(),
                            "arch": tauri_plugin_os::arch(),
                            "version": tauri_plugin_os::version(),
                            "locale": tauri_plugin_os::locale(),
                        });

                        // Broadcast host info back to Elixir
                        let _ =
                            pubsub_messages.broadcast("host_info", os_info.to_string().as_bytes());

                        *app_handle_messages.state::<ServerPort>().0.lock().unwrap() = Some(port);

                        // Create the main window
                        create_window(&app_handle_messages, port);
                    } else if msg == b"open_file_dialog" {
                        let ps = pubsub_messages.clone();
                        app_handle_messages
                            .dialog()
                            .file()
                            .add_filter("Firmware", &["fw"])
                            .pick_file(move |file_path| {
                                if let Some(path) = file_path {
                                    let path_str = path.to_string();
                                    let _ = ps.broadcast("file_dialog_result", path_str.as_bytes());
                                }
                            });
                    } else {
                        println!(
                            "[rust] received unknown message: {}",
                            String::from_utf8_lossy(msg)
                        );
                    }
                });

                let app_handle_tray = app_handle_clone.clone();
                pubsub_inner.subscribe("tray", move |msg| tray::update(&app_handle_tray, msg));

                // Subscription for opener messages
                let app_handle_opener = app_handle_clone.clone();
                pubsub_clone.subscribe("opener", move |msg| {
                    let url = String::from_utf8_lossy(msg);
                    let _ = app_handle_opener.opener().open_url(url, None::<&str>);
                });
            });

            // Start Elixir in background
            let app_handle_exit = app_handle.clone();
            tauri::async_runtime::spawn_blocking(move || {
                let rel_dir = app_handle.path().resource_dir().unwrap().join("rel");
                let mut command = elixir_command(&rel_dir);

                command.env("ELIXIRKIT_PUBSUB", pubsub.url());
                let status = command.status().expect("failed to start Elixir");

                app_handle_exit.exit(status.code().unwrap_or(1));
            });

            Ok(())
        })
        .build(tauri::generate_context!())
        .expect("error while running tauri application")
        .run(|_app, _event| {
            #[cfg(target_os = "macos")]
            if let tauri::RunEvent::Reopen { .. } = _event {
                show_main_window(_app);
            }
        });
}

pub(crate) fn show_main_window(app_handle: &tauri::AppHandle) {
    if let Some(window) = app_handle.get_webview_window("main") {
        let _ = window.unminimize();
        let _ = window.show();
        let _ = window.set_focus();
    }
}

pub(crate) fn open_path(app_handle: &tauri::AppHandle, path: &str) {
    let port = *app_handle.state::<ServerPort>().0.lock().unwrap();

    if let (Some(port), Some(window)) = (port, app_handle.get_webview_window("main")) {
        if let Ok(url) = format!("http://127.0.0.1:{port}{path}").parse() {
            let _ = window.navigate(url);
        }
        show_main_window(app_handle);
    }
}

fn create_window(app_handle: &tauri::AppHandle, port: u16) {
    let url = tauri::WebviewUrl::External(format!("http://127.0.0.1:{}", port).parse().unwrap());
    let window = tauri::WebviewWindowBuilder::new(app_handle, "main", url)
        .title("Nerves Desktop")
        .min_inner_size(800.0, 600.0)
        .maximized(true);

    // The page fills the title bar area itself, so it has to know that it is there.
    #[cfg(target_os = "macos")]
    let window = window
        .title_bar_style(tauri::TitleBarStyle::Overlay)
        .hidden_title(true)
        .initialization_script("document.documentElement.dataset.titlebar = 'overlay'");

    window.build().unwrap();
}

fn elixir_command(rel_dir: &std::path::Path) -> std::process::Command {
    if cfg!(debug_assertions) {
        let mut command = elixirkit::mix("phx.server", &[]);
        command.current_dir("..");
        command
    } else {
        let mut command = elixirkit::release(rel_dir, "nerves_desktop");
        command.env("PHX_SERVER", "true");
        command.env("PHX_HOST", "127.0.0.1");
        command.env(
            "SECRET_KEY_BASE",
            "qbrtWTv7bt5p5IfBKTLvCD63zIyK4tU694E5Hk8OtXnuwmiFGXLApIX+eNwNv0kT",
        );
        command
    }
}
