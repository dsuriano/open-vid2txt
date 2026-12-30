pub mod commands;
pub use commands::*;

use tauri::Manager;

/// Keep the window square while it resizes (min/max size live in
/// tauri.conf.json). Tauri has no aspect-ratio option: macOS enforces
/// it natively during the drag; elsewhere we snap after each resize.
fn lock_square(window: &tauri::WebviewWindow) {
    #[cfg(target_os = "macos")]
    if let Ok(ptr) = window.ns_window() {
        // SAFETY: Tauri returns a live NSWindow pointer for this window,
        // and setup runs on the main thread as AppKit requires.
        let ns_window = unsafe { &*(ptr as *const objc2_app_kit::NSWindow) };
        ns_window.setContentAspectRatio(objc2_foundation::NSSize::new(1.0, 1.0));
    }
    #[cfg(not(target_os = "macos"))]
    {
        let w = window.clone();
        window.on_window_event(move |event| {
            if let tauri::WindowEvent::Resized(size) = event {
                if size.width != size.height {
                    let side = size.width.max(size.height);
                    let _ = w.set_size(tauri::PhysicalSize::new(side, side));
                }
            }
        });
    }
}

pub fn run() {
    tauri::Builder::default()
        .setup(|app| {
            if let Some(window) = app.get_webview_window("main") {
                lock_square(&window);
                // The persistent NeMo daemon outlives batches; kill it
                // on exit or it leaks as an orphan python process.
                window.on_window_event(|event| {
                    if matches!(event, tauri::WindowEvent::Destroyed) {
                        commands::kill_nemo_daemon();
                    }
                });
            }
            Ok(())
        })
        .plugin(tauri_plugin_dialog::init())
        .plugin(tauri_plugin_process::init())
        .plugin(tauri_plugin_updater::Builder::new().build())
        .invoke_handler(tauri::generate_handler![
            commands::get_settings, commands::save_settings, commands::default_models_dir, commands::open_models_dir, commands::list_models,
            commands::model_status, commands::download_model, commands::delete_model, commands::list_history,
            commands::clear_history, commands::cancel_transcription, commands::transcribe_batch,
            commands::nemo_runtime_status, commands::ensure_nemo_runtime, commands::system_info,
        ])
        .run(tauri::generate_context!())
        .expect("error while running tauri application");
}
