//! Burn for Windows: live limits of Claude Code, Codex and Cursor in the taskbar, and what the
//! usage would cost at API prices in a panel above it.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

mod burn_files;
mod commands;
mod model;
mod panel;
mod proxy;
#[cfg(windows)]
mod shell;
mod system;
mod themes;
mod update;

use burn_core::Paths;
use model::Model;
use panel::Panel;
#[cfg(windows)]
use std::sync::Arc;
use system::SystemMetrics;
use tauri::{Emitter, Manager, WindowEvent};
use themes::Themes;

/// Appends a line to Burn's log (`%LOCALAPPDATA%\Burn\burn.log` on Windows, stderr elsewhere).
#[macro_export]
macro_rules! log {
    ($($t:tt)*) => { $crate::write_log(&format!($($t)*)) };
}

pub fn write_log(line: &str) {
    #[cfg(windows)]
    burn_taskbar::win::write_log(line);
    #[cfg(not(windows))]
    eprintln!("{line}");
}

fn main() {
    // Parse CLI flags before touching logs, user directories, single-instance locks, or Tauri.
    // Preview/demo flags are rejected fail-closed so they can never silently run the real backend.
    match parse_cli_args(std::env::args().skip(1)) {
        CliAction::CheckTheme(arg) => std::process::exit(check_theme(arg.as_deref())),
        CliAction::Reject(message) => {
            #[cfg(windows)]
            burn_taskbar::win::console::print_line(&message);
            #[cfg(not(windows))]
            eprintln!("{message}");
            std::process::exit(2);
        }
        CliAction::RunApp => {}
    }
    #[cfg(windows)]
    {
        burn_taskbar::win::init_log();
        log!("Burn {} on {}", env!("CARGO_PKG_VERSION"), burn_taskbar::win::os_description());
    }
    let paths = Paths::detect();
    let themes = Themes::new(&paths);
    let proxy = proxy::Proxy::new(&paths);
    let model = Model::with_account_sources(paths, vec![proxy.source()]);
    let cached_proxy = proxy.clone();
    model.set_proxy_reader(Box::new(move || cached_proxy.cached_view()));
    let launch_args: Vec<String> = std::env::args().collect();
    let burn_file_queue = burn_files::BurnFileQueue::new();
    let launched_with_burn = burn_file_queue.enqueue_from_args(&launch_args);

    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            // A second launch opens the panel and forwards any double-clicked `.burn` file.
            let queued = app.state::<burn_files::BurnFileQueue>().enqueue_from_args(&args);
            open_panel(app);
            if queued {
                burn_files::notify_opened(app);
            }
        }))
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(model.clone())
        .manage(proxy)
        .manage(themes.clone())
        .manage(burn_file_queue)
        .manage(std::sync::Arc::new(SystemMetrics::new()))
        .manage(Panel::new())
        .invoke_handler(tauri::generate_handler![
            commands::get_state,
            commands::set_period,
            commands::hide_panel,
            commands::panel_visible,
            commands::set_settings,
            commands::set_account_settings,
            commands::set_bar_config,
            commands::set_launch_at_login,
            commands::quit,
            commands::shelf_copy,
            commands::share_copy,
            commands::install_update,
            commands::shelf_delete,
            commands::content_resized,
            commands::set_theme,
            commands::read_theme_json,
            commands::preview_theme_json,
            commands::save_theme_new,
            commands::delete_created_theme,
            commands::duplicate_theme,
            commands::save_theme_image,
            commands::get_theme_studio_meta,
            commands::resolve_theme_scope,
            commands::open_themes_folder,
            commands::sample_system,
            commands::reset_system_metrics,
            burn_files::take_pending_burn_file,
            burn_files::pick_burn_file,
            burn_files::save_burn_file,
            proxy::cli_proxy,
        ])
        .setup(move |app| {
            let handle = app.handle().clone();
            model.set_listener(Box::new(move |snap| {
                let panel = handle.state::<Panel>();
                if panel.is_visible() {
                    let _ = handle.emit_to(panel::LABEL, "state", snap);
                } else {
                    // Defer snapshot IPC until the panel opens so hidden updates don't wake WebView2.
                    panel.mark_dirty();
                }
                push_widget(&handle);
            }));
            // Creates the themes folder, so it can be allowed below.
            let (handle, themed) = (app.handle().clone(), model.clone());
            themes.start(move |state| {
                themed.set_theme(state.clone());
                push_alert_colors(&handle);
            });
            // Shelf previews and theme pictures are shown straight from disk, and only from there.
            let scope = app.asset_protocol_scope();
            let _ = scope.allow_directory(model.shelf_dir(), true);
            let _ = scope.allow_directory(themes.folder(), true);
            if let Some(built_in) = themes.built_in_folder() {
                let _ = scope.allow_directory(built_in, true);
            }
            #[cfg(windows)]
            {
                model.set_launch_at_login(burn_taskbar::win::autostart::is_enabled());
                shell::start(app.handle())?;
                if launched_with_burn {
                    open_panel(app.handle());
                } else {
                    app.state::<Panel>().arm_initial_suspend(app.handle());
                }
            }
            #[cfg(not(windows))]
            {
                let _ = launched_with_burn;
                // Development off Windows: there is no taskbar, so the panel stays open.
                app.state::<Panel>().toggle(app.handle(), None);
            }
            model.start();
            update::start(app.handle());
            // Reset countdowns in the widget age between refreshes.
            let handle = app.handle().clone();
            std::thread::spawn(move || {
                loop {
                    std::thread::sleep(std::time::Duration::from_secs(60));
                    push_widget(&handle);
                }
            });
            Ok(())
        })
        .on_window_event(|window, event| match event {
            WindowEvent::Focused(false) if cfg!(windows) => {
                let panel = window.app_handle().state::<Panel>();
                if !panel.is_dialog_open() {
                    panel.hide(window.app_handle());
                }
            }
            WindowEvent::CloseRequested { api, .. } => {
                // Alt+F4 closes the panel, not the app.
                api.prevent_close();
                window.app_handle().state::<Panel>().hide(window.app_handle());
            }
            _ => {}
        })
        .build(tauri::generate_context!())
        .expect("build Burn")
        .run(|app, event| {
            if let tauri::RunEvent::Exit = event {
                // On the UI thread, before the process ends: close WebView2, remove the tray icon
                // and widget, and release Direct2D/DirectWrite COM objects outside ExitProcess.
                #[cfg(windows)]
                {
                    panel::shutdown(app);
                    burn_taskbar::win::shutdown();
                }
                #[cfg(not(windows))]
                let _ = app;
            }
        });
}

fn open_panel(app: &tauri::AppHandle) {
    let panel = app.state::<Panel>();
    if panel.is_visible() {
        return;
    }
    #[cfg(windows)]
    panel.toggle(app, burn_taskbar::win::current_anchor().map(shell::placement));
    #[cfg(not(windows))]
    panel.toggle(app, None);
}

/// Runs `burn --check-theme`: the exit code, with the verdict printed where the caller can read it.
fn check_theme(argument: Option<&str>) -> i32 {
    let paths = Paths::detect();
    let dirs = burn_core::theme::ThemeDirs { user: paths.themes_dir(), built_in: burn_core::theme::built_in_dir() };
    let (code, text) = dirs.check(argument, &burn_core::theme::font_installed);
    #[cfg(windows)]
    burn_taskbar::win::console::print_line(&text);
    #[cfg(not(windows))]
    println!("{text}");
    code
}

/// Sends the widget its entries, on the UI thread that owns it.
fn push_widget(app: &tauri::AppHandle) {
    #[cfg(windows)]
    {
        let entries = app.state::<Arc<Model>>().widget_entries();
        let _ = app.run_on_main_thread(move || shell::set_entries(&entries));
    }
    #[cfg(not(windows))]
    let _ = app;
}

/// Gives the widget the theme's alert colors, on the UI thread that owns it.
fn push_alert_colors(app: &tauri::AppHandle) {
    #[cfg(windows)]
    {
        let colors = themes::alert_colors(&app.state::<Arc<Themes>>().theme());
        let _ = app.run_on_main_thread(move || shell::set_alert_colors(colors));
    }
    #[cfg(not(windows))]
    let _ = app;
}

#[derive(Debug, PartialEq, Eq)]
enum CliAction {
    RunApp,
    CheckTheme(Option<String>),
    Reject(String),
}

fn is_disallowed_native_demo_flag(arg: &str) -> bool {
    let name = arg.split('=').next().unwrap_or(arg);
    matches!(
        name,
        "--preview"
            | "--demo"
            | "--proxy-demo"
            | "--proxy"
            | "--menu-bar"
            | "--settings"
            | "--themes"
            | "--theme-file"
            | "--themes-directory"
            | "--tab"
            | "--dark"
            | "--light"
    ) || ["--demo-", "--preview-", "--layout-", "--render-"].iter().any(|prefix| name.starts_with(prefix))
}

/// Validates CLI flags before any real app state or backend starts.
fn parse_cli_args(args: impl IntoIterator<Item = impl AsRef<str>>) -> CliAction {
    let list: Vec<_> = args.into_iter().collect();
    if let Some(flag) = list.iter().map(AsRef::as_ref).find(|arg| is_disallowed_native_demo_flag(arg)) {
        return CliAction::Reject(format!(
            "Burn: {flag} requires the isolated browser preview (`cd windows/ui && npm run dev`)."
        ));
    }
    if list.first().map(AsRef::as_ref) == Some("--check-theme") {
        return CliAction::CheckTheme(list.get(1).map(|arg| arg.as_ref().to_owned()));
    }
    CliAction::RunApp
}

#[cfg(test)]
mod cli_tests {
    use super::*;

    #[test]
    fn allows_normal_launch_and_check_theme() {
        assert_eq!(parse_cli_args(Vec::<&str>::new()), CliAction::RunApp);
        assert_eq!(parse_cli_args(["--check-theme"]), CliAction::CheckTheme(None));
        assert_eq!(parse_cli_args(["--check-theme", "aurora"]), CliAction::CheckTheme(Some("aurora".into())));
    }

    #[test]
    fn rejects_preview_and_demo_flags_fail_closed() {
        for flag in [
            "--preview",
            "--preview=true",
            "--demo",
            "--demo-bar",
            "--demo-accounts",
            "--layout-demo",
            "--proxy-demo=connected",
            "--proxy",
            "--menu-bar",
            "--render-bar",
            "--themes",
            "--settings",
            "--theme-file",
            "--theme-file=test.json",
            "--themes-directory",
            "--tab",
            "--dark",
            "--light",
        ] {
            assert!(matches!(parse_cli_args([flag]), CliAction::Reject(_)), "expected {flag} to be rejected");
        }
        assert!(matches!(parse_cli_args(["--preview", "--demo-bar"]), CliAction::Reject(_)));
        assert!(matches!(parse_cli_args(["--check-theme", "aurora", "--preview"]), CliAction::Reject(_)));
    }
}
