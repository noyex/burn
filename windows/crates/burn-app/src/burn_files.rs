//! Native `.burn` file intake (OS double-click / single-instance forwarding) and safe, size-bounded
//! file picker / save commands for Burn on Windows.
//!
//! Security properties:
//! - Never accepts arbitrary filesystem paths from the webview; files enter only through OS launch
//!   arguments or native OS Open/Save dialogs.
//! - Rejects non-regular files (directories, pipes, devices) and files larger than 512 KiB before
//!   loading them into memory, capping the actual read to `MAX_BURN_BYTES + 1` bytes.
//! - Never overwrites an existing `.burn` file written by a newer Burn format version (`version > 1`),
//!   even when overwrite is requested.

use crate::panel::{self, Panel};
use serde::Serialize;
use serde_json::Value;
use std::collections::VecDeque;
use std::fs::{self, File, OpenOptions};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{SystemTime, UNIX_EPOCH};
use tauri::{AppHandle, Emitter, State};

/// Maximum accepted `.burn` file size in bytes (512 KiB), matching `docs/burn-files.md`.
pub const MAX_BURN_BYTES: usize = 512 * 1024;
/// Current supported `.burn` format version.
pub const CURRENT_BURN_VERSION: i64 = 1;
/// Portable file extension (lowercase).
pub const BURN_EXTENSION: &str = "burn";

/// Safe payload handed to the webview after bounded native reading.
/// Carries only the filename stem/basename and UTF-8 text (or an error message), never raw paths.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BurnFilePayload {
    pub file_name: String,
    pub content: Option<String>,
    pub error: Option<String>,
}

/// Outcome of a native Save dialog export.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BurnSaveResult {
    pub file_name: String,
}

/// Holds `.burn` files delivered by OS double-click (cold launch or second instance) until the
/// webview asks for them, so launch races never lose an opened file.
#[derive(Default)]
pub struct BurnFileQueue {
    pending: Mutex<VecDeque<BurnFilePayload>>,
}

impl BurnFileQueue {
    pub fn new() -> Self {
        Self::default()
    }

    /// Scans CLI arguments for local `.burn` file paths, reads each with strict bounds, and enqueues
    /// the resulting payloads (or bounded read errors) in FIFO order for preview in the panel.
    pub fn enqueue_from_args(&self, args: &[String]) -> bool {
        let paths = extract_burn_paths(args);
        if paths.is_empty() {
            return false;
        }
        let mut guard = self.pending.lock().unwrap_or_else(|e| e.into_inner());
        for path in paths {
            let payload = match read_bounded_burn_file(&path) {
                Ok(ok) => ok,
                Err(err) => BurnFilePayload { file_name: safe_file_name(&path), content: None, error: Some(err) },
            };
            // Keep queue bounded even under repeated OS open bursts.
            if guard.len() >= 8 {
                guard.pop_front();
            }
            guard.push_back(payload);
        }
        true
    }

    pub fn take_pending(&self) -> Option<BurnFilePayload> {
        self.pending.lock().unwrap_or_else(|e| e.into_inner()).pop_front()
    }
}

/// Extracts candidate local `.burn` paths from process arguments, ignoring flags and URI schemes.
pub fn extract_burn_paths(args: &[String]) -> Vec<PathBuf> {
    args.iter()
        .skip(1)
        .filter_map(|raw| {
            let trimmed = raw.trim().trim_matches('"');
            if trimmed.is_empty() || trimmed.starts_with('-') || trimmed.starts_with('/') && cfg!(windows) {
                return None;
            }
            if looks_like_uri_scheme(trimmed) {
                return None;
            }
            let path = PathBuf::from(trimmed);
            has_burn_extension(&path).then_some(path)
        })
        .collect()
}

fn looks_like_uri_scheme(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    if lower.contains("://") {
        return true;
    }
    for blocked in ["file:", "http:", "https:", "javascript:", "data:", "mailto:", "vbscript:"] {
        if lower.starts_with(blocked) {
            return true;
        }
    }
    false
}

pub fn has_burn_extension(path: &Path) -> bool {
    path.extension().and_then(|ext| ext.to_str()).is_some_and(|ext| ext.eq_ignore_ascii_case(BURN_EXTENSION))
}

fn safe_file_name(path: &Path) -> String {
    path.file_name()
        .and_then(|n| n.to_str())
        .filter(|s| !s.is_empty())
        .map(ToOwned::to_owned)
        .unwrap_or_else(|| "file.burn".to_owned())
}

/// Reads a local regular `.burn` file bounded to `MAX_BURN_BYTES`, rejecting directories,
/// special files, oversized files, and non-UTF-8 content.
pub fn read_bounded_burn_file(path: &Path) -> Result<BurnFilePayload, String> {
    if !has_burn_extension(path) {
        return Err("Only .burn files can be imported here.".to_owned());
    }
    if !is_local_path(path) {
        return Err("Choose a .burn file on a local drive.".to_owned());
    }
    let meta = fs::symlink_metadata(path).map_err(|_| "Could not access the selected .burn file.".to_owned())?;
    if !meta.is_file() {
        return Err("Selected item is not a regular file.".to_owned());
    }
    if meta.len() > MAX_BURN_BYTES as u64 {
        return Err(format!("File is larger than {MAX_BURN_BYTES} bytes."));
    }
    let file = File::open(path).map_err(|_| "Could not open the selected .burn file.".to_owned())?;
    let mut buf = Vec::with_capacity((meta.len() as usize).min(MAX_BURN_BYTES));
    file.take(MAX_BURN_BYTES as u64 + 1)
        .read_to_end(&mut buf)
        .map_err(|_| "Could not read the selected .burn file.".to_owned())?;
    if buf.len() > MAX_BURN_BYTES {
        return Err(format!("File is larger than {MAX_BURN_BYTES} bytes."));
    }
    let content = String::from_utf8(buf).map_err(|_| "File is not valid UTF-8 text.".to_owned())?;
    Ok(BurnFilePayload { file_name: safe_file_name(path), content: Some(content), error: None })
}

#[cfg(windows)]
fn is_local_path(path: &Path) -> bool {
    use std::path::{Component, Prefix};
    use windows::Win32::Storage::FileSystem::GetDriveTypeW;
    use windows::core::PCWSTR;

    let mut components = path.components();
    let Some(Component::Prefix(prefix)) = components.next() else {
        return false;
    };
    let Prefix::Disk(drive) = prefix.kind() else {
        return false;
    };
    if components.next() != Some(Component::RootDir) {
        return false;
    }
    let root = [u16::from(drive), u16::from(b':'), u16::from(b'\\'), 0];
    // Removable, fixed, optical and RAM drives.
    matches!(unsafe { GetDriveTypeW(PCWSTR(root.as_ptr())) }, 2 | 3 | 5 | 6)
}

#[cfg(not(windows))]
fn is_local_path(path: &Path) -> bool {
    path.is_absolute()
}

/// Probes whether an existing file on disk is a `.burn` file written by a newer Burn version.
pub fn probe_newer_burn_version(path: &Path) -> Option<i64> {
    let meta = fs::symlink_metadata(path).ok()?;
    if !meta.is_file() || meta.len() > MAX_BURN_BYTES as u64 {
        return None;
    }
    let file = File::open(path).ok()?;
    let mut buf = Vec::new();
    file.take(MAX_BURN_BYTES as u64 + 1).read_to_end(&mut buf).ok()?;
    if buf.len() > MAX_BURN_BYTES {
        return None;
    }
    let parsed: Value = serde_json::from_slice(&buf).ok()?;
    let obj = parsed.as_object()?;
    if obj.get("format")?.as_str()? != "burn" {
        return None;
    }
    let version = obj.get("version")?.as_i64()?;
    (version > CURRENT_BURN_VERSION).then_some(version)
}

/// Ensures the path ends in `.burn`.
pub fn ensure_burn_extension(path: &Path) -> PathBuf {
    if has_burn_extension(path) {
        return path.to_path_buf();
    }
    let mut name = path.as_os_str().to_os_string();
    name.push(".burn");
    PathBuf::from(name)
}

/// Picks a non-colliding sibling path (`name-2.burn`, `name-3.burn`, ...).
pub fn non_colliding_path(path: &Path) -> PathBuf {
    if !path.exists() {
        return path.to_path_buf();
    }
    let parent = path.parent().unwrap_or_else(|| Path::new("."));
    let stem = path.file_stem().and_then(|s| s.to_str()).unwrap_or("burn");
    let ext = path.extension().and_then(|s| s.to_str());
    for n in 2..10_000 {
        let candidate_name = match ext {
            Some(ext) if !ext.is_empty() => format!("{stem}-{n}.{ext}"),
            _ => format!("{stem}-{n}"),
        };
        let candidate = parent.join(candidate_name);
        if !candidate.exists() {
            return candidate;
        }
    }
    path.to_path_buf()
}

/// Writes exported `.burn` text atomically with size cap, sibling collision avoidance when
/// `allow_overwrite` is false, and strict protection against overwriting newer-version `.burn` files.
pub fn write_burn_file_safely(path: &Path, content: &str, allow_overwrite: bool) -> Result<PathBuf, String> {
    let bytes = content.as_bytes();
    if bytes.len() > MAX_BURN_BYTES {
        return Err(format!("Exported .burn file exceeds {MAX_BURN_BYTES} bytes."));
    }
    let normalized = ensure_burn_extension(path);
    if !is_local_path(&normalized) {
        return Err("Choose an export destination on a local drive.".to_owned());
    }
    let target = if normalized.exists() {
        if allow_overwrite {
            if let Some(version) = probe_newer_burn_version(&normalized) {
                return Err(format!("Refusing to overwrite .burn file from newer Burn version {version}."));
            }
            normalized
        } else {
            non_colliding_path(&normalized)
        }
    } else {
        normalized
    };

    let parent = target.parent().ok_or_else(|| "Invalid export destination.".to_owned())?;
    fs::create_dir_all(parent).map_err(|e| format!("Could not prepare export folder: {e}"))?;

    let stamp = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let temp = parent.join(format!(".burn-export-{}-{stamp}.tmp", std::process::id()));
    let mut f = OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&temp)
        .map_err(|e| format!("Could not create export: {e}"))?;
    let write_res = (|| -> std::io::Result<()> {
        f.write_all(bytes)?;
        f.sync_all()?;
        drop(f);
        Ok(())
    })();
    if let Err(e) = write_res {
        let _ = fs::remove_file(&temp);
        return Err(format!("Could not write .burn file: {e}"));
    }

    let result = publish_new_file(&temp, &target);
    let _ = fs::remove_file(&temp);
    result.map(|()| target).map_err(|err| format!("Could not finalize .burn file: {err}"))
}

#[cfg(windows)]
fn publish_new_file(temp: &Path, target: &Path) -> std::io::Result<()> {
    use std::os::windows::ffi::OsStrExt;
    use windows::Win32::Storage::FileSystem::{MOVE_FILE_FLAGS, MoveFileExW};
    use windows::core::PCWSTR;

    let source: Vec<u16> = temp.as_os_str().encode_wide().chain([0]).collect();
    let dest: Vec<u16> = target.as_os_str().encode_wide().chain([0]).collect();
    if unsafe { MoveFileExW(PCWSTR(source.as_ptr()), PCWSTR(dest.as_ptr()), MOVE_FILE_FLAGS(0)) }.is_err() {
        return Err(std::io::Error::last_os_error());
    }
    Ok(())
}

#[cfg(not(windows))]
fn publish_new_file(temp: &Path, target: &Path) -> std::io::Result<()> {
    fs::hard_link(temp, target)
}

/// Sanitizes a suggested filename for the OS save dialog.
pub fn sanitize_suggested_name(raw: &str) -> String {
    let mut slug = String::new();
    let mut prev_dash = false;
    for ch in raw.chars() {
        if ch.is_ascii_alphanumeric() {
            slug.push(ch.to_ascii_lowercase());
            prev_dash = false;
        } else if !slug.is_empty() && !prev_dash {
            slug.push('-');
            prev_dash = true;
        }
        if slug.len() >= 48 {
            break;
        }
    }
    while slug.ends_with('-') {
        slug.pop();
    }
    if slug.is_empty() {
        slug.push_str("burn-export");
    }
    format!("{slug}.{BURN_EXTENSION}")
}

/// Notifies the panel webview that a new `.burn` file arrived from OS double-click.
pub fn notify_opened(app: &AppHandle) {
    let _ = app.emit_to(panel::LABEL, "burn-file-opened", ());
}

// MARK: - Tauri IPC Commands

/// Returns the next OS-opened `.burn` file queued at launch or via single-instance forwarding.
#[tauri::command]
pub fn take_pending_burn_file(queue: State<'_, BurnFileQueue>) -> Option<BurnFilePayload> {
    queue.take_pending()
}

/// Opens a native `.burn` file picker and returns the bounded UTF-8 file payload.
#[tauri::command]
pub async fn pick_burn_file(panel: State<'_, Panel>) -> Result<Option<BurnFilePayload>, String> {
    panel.set_dialog_open(true);
    let chosen = tauri::async_runtime::spawn_blocking(native_open_dialog).await;
    panel.set_dialog_open(false);

    match chosen.map_err(|e| e.to_string())? {
        Some(path) => match read_bounded_burn_file(&path) {
            Ok(payload) => Ok(Some(payload)),
            Err(err) => Ok(Some(BurnFilePayload { file_name: safe_file_name(&path), content: None, error: Some(err) })),
        },
        None => Ok(None),
    }
}

/// Opens a native Save dialog and writes the `.burn` export atomically with version protection.
#[tauri::command]
pub async fn save_burn_file(
    panel: State<'_, Panel>,
    suggested_name: String,
    content: String,
) -> Result<Option<BurnSaveResult>, String> {
    if content.len() > MAX_BURN_BYTES {
        return Err(format!("Exported .burn file exceeds {MAX_BURN_BYTES} bytes."));
    }
    let clean_name = sanitize_suggested_name(&suggested_name);
    panel.set_dialog_open(true);
    let chosen = tauri::async_runtime::spawn_blocking(move || native_save_dialog(&clean_name)).await;
    panel.set_dialog_open(false);

    let Some(path) = chosen.map_err(|e| e.to_string())? else {
        return Ok(None);
    };
    let written = write_burn_file_safely(&path, &content, false)?;
    Ok(Some(BurnSaveResult { file_name: safe_file_name(&written) }))
}

// MARK: - Native OS Dialogs

#[cfg(windows)]
fn native_open_dialog() -> Option<PathBuf> {
    use windows::Win32::Foundation::HWND;
    use windows::Win32::UI::Controls::Dialogs::{
        GetOpenFileNameW, OFN_EXPLORER, OFN_FILEMUSTEXIST, OFN_NOCHANGEDIR, OFN_PATHMUSTEXIST, OPENFILENAMEW,
    };
    use windows::core::{PCWSTR, PWSTR};

    let filter: Vec<u16> = "Burn Portable File (*.burn)\0*.burn\0\0".encode_utf16().collect();
    let title: Vec<u16> = "Import .burn file\0".encode_utf16().collect();
    let def_ext: Vec<u16> = "burn\0".encode_utf16().collect();
    let mut file_buf = vec![0u16; 4096];

    let mut ofn = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: HWND::default(),
        lpstrFilter: PCWSTR(filter.as_ptr()),
        nFilterIndex: 1,
        lpstrFile: PWSTR(file_buf.as_mut_ptr()),
        nMaxFile: file_buf.len() as u32,
        lpstrTitle: PCWSTR(title.as_ptr()),
        lpstrDefExt: PCWSTR(def_ext.as_ptr()),
        Flags: OFN_EXPLORER | OFN_FILEMUSTEXIST | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR,
        ..Default::default()
    };

    let ok = unsafe { GetOpenFileNameW(&mut ofn) }.as_bool();
    if !ok {
        return None;
    }
    let len = file_buf.iter().position(|&c| c == 0).unwrap_or(file_buf.len());
    let path = String::from_utf16_lossy(&file_buf[..len]);
    (!path.is_empty()).then(|| PathBuf::from(path))
}

#[cfg(windows)]
fn native_save_dialog(suggested_name: &str) -> Option<PathBuf> {
    use windows::Win32::Foundation::HWND;
    use windows::Win32::UI::Controls::Dialogs::{
        GetSaveFileNameW, OFN_EXPLORER, OFN_NOCHANGEDIR, OFN_PATHMUSTEXIST, OPENFILENAMEW,
    };
    use windows::core::{PCWSTR, PWSTR};

    let filter: Vec<u16> = "Burn Portable File (*.burn)\0*.burn\0\0".encode_utf16().collect();
    let title: Vec<u16> = "Export .burn file\0".encode_utf16().collect();
    let def_ext: Vec<u16> = "burn\0".encode_utf16().collect();
    let mut file_buf = vec![0u16; 4096];
    for (dst, src) in file_buf.iter_mut().zip(suggested_name.encode_utf16()) {
        *dst = src;
    }

    let mut ofn = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        hwndOwner: HWND::default(),
        lpstrFilter: PCWSTR(filter.as_ptr()),
        nFilterIndex: 1,
        lpstrFile: PWSTR(file_buf.as_mut_ptr()),
        nMaxFile: file_buf.len() as u32,
        lpstrTitle: PCWSTR(title.as_ptr()),
        lpstrDefExt: PCWSTR(def_ext.as_ptr()),
        Flags: OFN_EXPLORER | OFN_PATHMUSTEXIST | OFN_NOCHANGEDIR,
        ..Default::default()
    };

    let ok = unsafe { GetSaveFileNameW(&mut ofn) }.as_bool();
    if !ok {
        return None;
    }
    let len = file_buf.iter().position(|&c| c == 0).unwrap_or(file_buf.len());
    let path = String::from_utf16_lossy(&file_buf[..len]);
    (!path.is_empty()).then(|| PathBuf::from(path))
}

#[cfg(not(windows))]
fn native_open_dialog() -> Option<PathBuf> {
    None
}

#[cfg(not(windows))]
fn native_save_dialog(_suggested_name: &str) -> Option<PathBuf> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(label: &str) -> PathBuf {
        let stamp = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
        let dir = std::env::temp_dir().join(format!("burn-files-test-{label}-{}-{stamp}", std::process::id()));
        fs::create_dir_all(&dir).expect("create temp test dir");
        dir
    }

    #[test]
    fn extracts_only_local_burn_paths_from_cli_args() {
        let args = vec![
            "burn.exe".to_owned(),
            "--check-theme".to_owned(),
            "https://example.com/evil.burn".to_owned(),
            "file:///etc/passwd.burn".to_owned(),
            "readme.json".to_owned(),
            "C:\\Users\\demo\\studio.burn".to_owned(),
            "C:\\Users\\demo\\midnight.BURN".to_owned(),
        ];
        let found = extract_burn_paths(&args);
        assert_eq!(found.len(), 2);
        assert_eq!(found[0], PathBuf::from("C:\\Users\\demo\\studio.burn"));
        assert_eq!(found[1], PathBuf::from("C:\\Users\\demo\\midnight.BURN"));
    }

    #[test]
    fn bounded_read_rejects_oversized_directory_and_non_burn_files() {
        let dir = temp_dir("bounded-read");

        // Directory rejected
        assert!(read_bounded_burn_file(&dir).is_err());

        // Non-.burn extension rejected
        let json = dir.join("theme.json");
        fs::write(&json, "{}").unwrap();
        assert!(read_bounded_burn_file(&json).is_err());

        // Oversized .burn rejected before loading
        let huge = dir.join("huge.burn");
        fs::write(&huge, vec![b'a'; MAX_BURN_BYTES + 1]).unwrap();
        let err = read_bounded_burn_file(&huge).unwrap_err();
        assert!(err.contains("larger than"), "unexpected err: {err}");

        // Valid bounded .burn read succeeds
        let ok = dir.join("ok.burn");
        let text = "{\"format\":\"burn\",\"version\":1}\n";
        fs::write(&ok, text).unwrap();
        let payload = read_bounded_burn_file(&ok).unwrap();
        assert_eq!(payload.file_name, "ok.burn");
        assert_eq!(payload.content.as_deref(), Some(text));
        assert_eq!(payload.error, None);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn safe_write_protects_future_version_and_picks_non_colliding_sibling() {
        let dir = temp_dir("safe-write");

        let target = dir.join("profile.burn");
        let first = write_burn_file_safely(&target, "{\"format\":\"burn\",\"version\":1}\n", false).unwrap();
        assert_eq!(first, target);

        // Non-overwrite picks sibling
        let second = write_burn_file_safely(&target, "{\"format\":\"burn\",\"version\":1}\n", false).unwrap();
        assert_eq!(second, dir.join("profile-2.burn"));

        // Future version on disk is NEVER overwritten even when allow_overwrite = true
        let future = dir.join("future.burn");
        let future_bytes = "{\"format\":\"burn\",\"version\":99,\"kind\":\"theme\",\"theme\":{}}\n";
        fs::write(&future, future_bytes).unwrap();
        let err = write_burn_file_safely(&future, "{\"format\":\"burn\",\"version\":1}\n", true).unwrap_err();
        assert!(err.contains("newer Burn version 99"), "unexpected err: {err}");
        assert_eq!(fs::read_to_string(&future).unwrap(), future_bytes);

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn queue_enqueues_valid_and_invalid_opened_files_without_losing_order() {
        let dir = temp_dir("queue");
        let valid = dir.join("demo.burn");
        fs::write(&valid, "{\"format\":\"burn\",\"version\":1}\n").unwrap();
        let missing = dir.join("missing.burn");
        let third = dir.join("third.burn");
        fs::write(&third, "{\"format\":\"burn\",\"version\":1}\n").unwrap();

        let queue = BurnFileQueue::new();
        assert!(queue.enqueue_from_args(&[
            "burn.exe".to_owned(),
            valid.to_string_lossy().into_owned(),
            missing.to_string_lossy().into_owned(),
        ]));
        assert!(queue.enqueue_from_args(&["burn.exe".to_owned(), third.to_string_lossy().into_owned()]));

        let first = queue.take_pending().expect("first queued item");
        assert_eq!(first.file_name, "demo.burn");
        assert!(first.content.is_some());
        assert!(first.error.is_none());

        let second = queue.take_pending().expect("second queued item");
        assert_eq!(second.file_name, "missing.burn");
        assert!(second.content.is_none());
        assert!(second.error.is_some());

        let third_item = queue.take_pending().expect("third queued item");
        assert_eq!(third_item.file_name, "third.burn");
        assert!(third_item.content.is_some());
        assert!(third_item.error.is_none());

        assert!(queue.take_pending().is_none());
        let _ = fs::remove_dir_all(&dir);
    }
}
