//! The panel: one frameless, transparent webview window that opens next to the widget, away
//! from the taskbar, and hides on Esc or a click anywhere else.

use crate::model::Model;
use crate::system::SystemMetrics;
use burn_taskbar::layout::{Edge, Rect, panel_rect};
#[cfg(windows)]
use std::sync::Condvar;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tauri::{AppHandle, Emitter, Manager, PhysicalPosition, PhysicalSize, WebviewWindow};

pub const LABEL: &str = "panel";
/// Space between the panel's blocks and the taskbar / screen edges, like Windows 11 flyouts.
/// The window itself carries a transparent margin for the blocks' shadows (see the UI), so the
/// visible gap is this plus that margin.
const GAP: f64 = 2.0;
/// A click on the widget right after the panel lost focus to it must not reopen it.
const REOPEN_GUARD: Duration = Duration::from_millis(300);
/// Hidden this long, the webview is suspended (its renderer frees memory and stops running scripts).
#[cfg(windows)]
const SUSPEND_AFTER: Duration = Duration::from_secs(30);

/// Where the panel hangs, in screen pixels.
#[derive(Clone, Copy, Debug)]
pub struct Placement {
    pub anchor: Rect,
    pub edge: Edge,
    pub work: Rect,
    pub scale: f64,
}

#[derive(Default)]
struct PanelState {
    visible: bool,
    hidden_at: Option<Instant>,
    placement: Option<Placement>,
    /// Content size in CSS pixels, as the page last reported it.
    size: Option<(f64, f64)>,
    /// True while a native OS Open/Save dialog is active so focus loss does not dismiss the panel.
    dialog_open: bool,
    /// True when model state changed while hidden; flushed before `panel-shown` on next open.
    dirty: bool,
    /// Next deadline to suspend the hidden WebView2, driven by one reusable waiter thread.
    #[cfg(windows)]
    suspend_at: Option<Instant>,
    #[cfg(windows)]
    suspend_worker_started: bool,
}

pub struct Panel {
    state: Mutex<PanelState>,
    #[cfg(windows)]
    suspend_signal: Condvar,
}

impl Panel {
    pub fn new() -> Panel {
        Panel {
            state: Mutex::new(PanelState::default()),
            #[cfg(windows)]
            suspend_signal: Condvar::new(),
        }
    }

    pub fn is_visible(&self) -> bool {
        self.state.lock().map(|s| s.visible).unwrap_or(false)
    }

    pub fn is_dialog_open(&self) -> bool {
        self.state.lock().map(|s| s.dialog_open).unwrap_or(false)
    }

    pub fn set_dialog_open(&self, open: bool) {
        if let Ok(mut s) = self.state.lock() {
            s.dialog_open = open;
            #[cfg(windows)]
            if open {
                s.suspend_at = None;
                self.suspend_signal.notify_one();
            }
        }
    }

    /// Atomically checks whether the panel is visible; if hidden, marks it dirty so the next open
    /// flushes a fresh snapshot before `panel-shown`. Returns `true` if the panel is currently visible.
    pub fn mark_dirty_if_hidden(&self) -> bool {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if s.visible {
            true
        } else {
            s.dirty = true;
            false
        }
    }

    /// Arms WebView2 suspension shortly after launch so a never-opened panel doesn't hold renderer RAM.
    #[cfg(windows)]
    pub fn arm_initial_suspend(&self, app: &AppHandle) {
        self.schedule_suspend(app);
    }

    /// Opens the panel at `placement`, or closes it when it's open.
    pub fn toggle(&self, app: &AppHandle, placement: Option<Placement>) {
        let Some(window) = app.get_webview_window(LABEL) else { return };
        let was_dirty;
        {
            let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if s.visible {
                drop(s);
                self.hide(app);
                return;
            }
            if s.hidden_at.is_some_and(|t| t.elapsed() < REOPEN_GUARD) {
                return;
            }
            if placement.is_some() {
                s.placement = placement;
            }
            s.visible = true;
            was_dirty = std::mem::take(&mut s.dirty);
            #[cfg(windows)]
            {
                s.suspend_at = None;
                self.suspend_signal.notify_one();
            }
        }
        self.place(&window);
        #[cfg(windows)]
        set_webview_active(&window, true);
        let _ = window.show();
        if let Err(e) = window.set_focus() {
            crate::log!("focusing the panel failed: {e}");
        }
        if was_dirty && let Some(model) = app.try_state::<Arc<Model>>() {
            let _ = app.emit_to(LABEL, "state", model.snapshot());
        }
        let _ = app.emit_to(LABEL, "panel-shown", ());
        if let Some(model) = app.try_state::<Arc<Model>>() {
            model.panel_opened();
        }
        crate::update::panel_opened(app);
    }

    pub fn hide(&self, app: &AppHandle) {
        {
            let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if !s.visible {
                return;
            }
            s.visible = false;
            s.hidden_at = Some(Instant::now());
        }
        if let Some(window) = app.get_webview_window(LABEL) {
            let _ = window.hide();
            #[cfg(windows)]
            {
                set_webview_visible(&window, false);
                self.schedule_suspend(app);
            }
        }
        if let Some(metrics) = app.try_state::<Arc<SystemMetrics>>() {
            metrics.mark_reset();
        }
        let _ = app.emit_to(LABEL, "panel-hidden", ());
    }

    /// The page measured its content; resize the window around it.
    pub fn content_resized(&self, app: &AppHandle, width: f64, height: f64) {
        {
            let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if s.size == Some((width, height)) {
                return;
            }
            s.size = Some((width, height));
        }
        if let Some(window) = app.get_webview_window(LABEL) {
            self.place(&window);
        }
    }

    /// Schedules suspension after `SUSPEND_AFTER` on a single reusable waiter thread.
    #[cfg(windows)]
    fn schedule_suspend(&self, app: &AppHandle) {
        let mut s = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if s.visible || s.dialog_open {
            return;
        }
        s.suspend_at = Some(Instant::now() + SUSPEND_AFTER);
        let should_spawn = !s.suspend_worker_started;
        if should_spawn {
            s.suspend_worker_started = true;
        }
        self.suspend_signal.notify_one();
        drop(s);

        if should_spawn {
            let app = app.clone();
            let _ = std::thread::Builder::new().name("burn-panel-suspend".into()).spawn(move || {
                loop {
                    let panel = app.state::<Panel>();
                    let mut guard = panel.state.lock().unwrap_or_else(|e| e.into_inner());
                    let Some(deadline) = guard.suspend_at else {
                        guard = panel.suspend_signal.wait(guard).unwrap_or_else(|e| e.into_inner());
                        drop(guard);
                        continue;
                    };
                    let now = Instant::now();
                    if now < deadline {
                        let (next, _) = panel
                            .suspend_signal
                            .wait_timeout(guard, deadline.saturating_duration_since(now))
                            .unwrap_or_else(|e| e.into_inner());
                        drop(next);
                        continue;
                    }
                    let login_active = app
                        .try_state::<Arc<crate::proxy::Proxy>>()
                        .is_some_and(|p| p.has_active_login());
                    if !guard.visible && !guard.dialog_open && login_active {
                        // OAuth sign-in polls from the page while the browser has focus; postpone suspension.
                        guard.suspend_at = Some(Instant::now() + SUSPEND_AFTER);
                        drop(guard);
                        continue;
                    }
                    guard.suspend_at = None;
                    let should_suspend = !guard.visible && !guard.dialog_open;
                    drop(guard);
                    if should_suspend && let Some(window) = app.get_webview_window(LABEL) {
                        suspend_if_still_hidden(&app, &window);
                    }
                }
            });
        }
    }

    /// Sizes and positions the window from the last placement and content size.
    fn place(&self, window: &WebviewWindow) {
        let (placement, size) = {
            let s = self.state.lock().unwrap_or_else(|e| e.into_inner());
            (s.placement, s.size)
        };
        let (w, h) = size.unwrap_or((332.0, 480.0));
        let Some(p) = placement else {
            // No anchor (development off Windows): keep wherever the window is.
            let _ = window.set_size(tauri::LogicalSize::new(w, h));
            return;
        };
        let px = ((w * p.scale).ceil() as i32, (h * p.scale).ceil() as i32);
        let rect = panel_rect(p.edge, p.anchor, p.work, px, (GAP * p.scale).round() as i32);
        let _ = window.set_size(PhysicalSize::new(rect.width() as u32, rect.height() as u32));
        let _ = window.set_position(PhysicalPosition::new(rect.left, rect.top));
    }
}

/// Closes the WebView2 controller before process exit.
///
/// On Windows shutdown (`WM_ENDSESSION`), `tao` invokes `RunEvent::Exit` and then calls
/// `std::process::exit(0)` without dropping the event loop or its webviews. Closing the
/// controller here tears down WebView2's composition surface cleanly before `ExitProcess`.
#[cfg(windows)]
pub fn shutdown(app: &AppHandle) {
    if let Some(window) = app.get_webview_window(LABEL) {
        let _ = window.with_webview(|webview| unsafe {
            let _ = webview.controller().Close();
        });
    }
}

#[cfg(windows)]
fn set_webview_visible(window: &WebviewWindow, visible: bool) {
    let _ = window.with_webview(move |webview| unsafe {
        let _ = webview.controller().SetIsVisible(visible);
    });
}

/// Wakes the webview before the panel shows (making it visible resumes a suspended one).
#[cfg(windows)]
fn set_webview_active(window: &WebviewWindow, active: bool) {
    let _ = window.with_webview(move |webview| unsafe {
        let _ = webview.controller().SetIsVisible(active);
    });
}

/// Suspends the webview on its UI thread after re-verifying that the panel did not reopen,
/// open a dialog, or start a proxy sign-in while this closure was queued.
#[cfg(windows)]
fn suspend_if_still_hidden(app: &AppHandle, window: &WebviewWindow) {
    use webview2_com::Microsoft::Web::WebView2::Win32::{ICoreWebView2_3, ICoreWebView2TrySuspendCompletedHandler};
    use windows::core::Interface;
    let app = app.clone();
    let _ = window.with_webview(move |webview| unsafe {
        let panel = app.state::<Panel>();
        let login_active =
            app.try_state::<Arc<crate::proxy::Proxy>>().is_some_and(|p| p.has_active_login());
        let still_ok = panel
            .state
            .lock()
            .map(|s| !s.visible && !s.dialog_open && !login_active)
            .unwrap_or(false);
        if !still_ok {
            return;
        }
        let controller = webview.controller();
        let _ = controller.SetIsVisible(false);
        if let Ok(core) = controller.CoreWebView2()
            && let Ok(core) = core.cast::<ICoreWebView2_3>()
        {
            match core.TrySuspend(None::<&ICoreWebView2TrySuspendCompletedHandler>) {
                Ok(()) => crate::log!("panel hidden for a while, webview suspended"),
                Err(e) => crate::log!("suspending the webview failed: {e:?}"),
            }
        }
    });
}
