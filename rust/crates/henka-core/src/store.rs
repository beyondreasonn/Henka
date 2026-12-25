//! App-private JSON store, safe cache removal, and storage accounting.
//!
//! These were previously implemented in Dart. Keeping them in Rust gives one tested,
//! bounded implementation shared by the Android app and host tests.

use crate::error::{CoreError, CoreResult};
use std::fs;
use std::io::Write;
use std::path::{Component, Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

/// Persisted settings/history/queue files are small; refuse anything larger.
pub const MAX_STORE_BYTES: usize = 8 * 1024 * 1024;

fn validate_name(name: &str) -> CoreResult<()> {
    if name.is_empty() || name.len() > 32 {
        return Err(CoreError::invalid_input("Store name must be 1-32 characters."));
    }
    if name.starts_with('.') || name.contains("..") {
        return Err(CoreError::invalid_input("Store name is not allowed."));
    }
    if !name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
        return Err(CoreError::invalid_input("Store name may only contain letters, digits, '_' and '-'."));
    }
    Ok(())
}

fn store_file(dir: &str, name: &str) -> CoreResult<PathBuf> {
    validate_name(name)?;
    if dir.trim().is_empty() {
        return Err(CoreError::invalid_input("Store directory is empty."));
    }
    Ok(Path::new(dir).join(format!("{name}.json")))
}

/// Validate and atomically write a JSON document as `<dir>/<name>.json`.
///
/// The JSON text is parsed before writing, written to a temporary sibling, flushed, and renamed
/// over the destination so a crash or full disk cannot leave a half-written store file.
pub fn write_store(dir: &str, name: &str, json_text: &str) -> CoreResult<()> {
    let path = store_file(dir, name)?;
    if json_text.len() > MAX_STORE_BYTES {
        return Err(CoreError::invalid_input("Store document exceeds the 8 MiB limit."));
    }
    serde_json::from_str::<serde_json::Value>(json_text)
        .map_err(|e| CoreError::invalid_input(format!("Refusing to store invalid JSON: {e}")))?;
    fs::create_dir_all(dir).map_err(|e| CoreError::io("Cannot create app data directory", e))?;
    let stamp = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);
    let tmp = Path::new(dir).join(format!(".{name}.json.tmp-{}-{stamp}", std::process::id()));
    let write_result = (|| -> std::io::Result<()> {
        let mut file = fs::File::create(&tmp)?;
        file.write_all(json_text.as_bytes())?;
        file.flush()?;
        file.sync_all()?;
        fs::rename(&tmp, &path)?;
        Ok(())
    })();
    if let Err(e) = write_result {
        let _ = fs::remove_file(&tmp);
        return Err(CoreError::io("Cannot save app data", e));
    }
    Ok(())
}

/// Read `<dir>/<name>.json` as text, enforcing a byte cap. Returns `None` when absent.
pub fn read_store(dir: &str, name: &str, max_bytes: Option<u64>) -> CoreResult<Option<String>> {
    let path = store_file(dir, name)?;
    let limit = max_bytes
        .map(|m| m as usize)
        .unwrap_or(MAX_STORE_BYTES)
        .min(MAX_STORE_BYTES);
    let meta = match fs::symlink_metadata(&path) {
        Ok(m) => m,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(CoreError::io("Cannot open app data", e)),
    };
    if !meta.file_type().is_file() {
        return Err(CoreError::invalid_input("Store path is not a regular file."));
    }
    if meta.len() > limit as u64 {
        return Err(CoreError::invalid_input("Store file exceeds the allowed size."));
    }
    let text = fs::read_to_string(&path).map_err(|e| CoreError::io("Cannot read app data", e))?;
    Ok(Some(text))
}

/// Lexically resolve a candidate path and confirm it stays strictly inside `root`.
fn contained_path(root: &str, candidate: &str) -> CoreResult<(PathBuf, PathBuf)> {
    let root_path = Path::new(root);
    if !root_path.is_absolute() || root.len() < 8 {
        return Err(CoreError::invalid_input("Cache root is not an absolute path."));
    }
    let root_clean: PathBuf = root_path.components().collect();
    let candidate_path = Path::new(candidate);
    if !candidate_path.is_absolute() {
        return Err(CoreError::invalid_input("Refusing to remove a relative path."));
    }
    let mut clean = PathBuf::new();
    for component in candidate_path.components() {
        match component {
            Component::ParentDir => {
                return Err(CoreError::invalid_input("Refusing to remove a path containing '..'."));
            }
            Component::CurDir => {}
            other => clean.push(other.as_os_str()),
        }
    }
    if clean == root_clean || !clean.starts_with(&root_clean) {
        return Err(CoreError::invalid_input("Refusing to touch a path outside Henka's cache."));
    }
    Ok((root_clean, clean))
}

/// Remove a file or directory tree only when it is strictly inside `root`. Symlinks are removed
/// as links and never followed. Returns `true` if something was removed.
pub fn remove_within(root: &str, candidate: &str) -> CoreResult<bool> {
    let (_, clean) = contained_path(root, candidate)?;
    let meta = match fs::symlink_metadata(&clean) {
        Ok(m) => m,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(e) => return Err(CoreError::io("Cannot inspect cache path", e)),
    };
    if meta.file_type().is_dir() {
        fs::remove_dir_all(&clean).map_err(|e| CoreError::io("Cannot remove cache directory", e))?;
    } else {
        fs::remove_file(&clean).map_err(|e| CoreError::io("Cannot remove cache file", e))?;
    }
    Ok(true)
}

/// Recursively total file lengths without following symlinks. Missing paths count as zero.
pub fn dir_size(path: &str) -> CoreResult<u64> {
    let root = Path::new(path);
    let meta = match fs::symlink_metadata(root) {
        Ok(m) => m,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(0),
        Err(e) => return Err(CoreError::io("Cannot inspect directory", e)),
    };
    if meta.file_type().is_file() {
        return Ok(meta.len());
    }
    if !meta.file_type().is_dir() {
        return Ok(0);
    }
    let mut total = 0u64;
    let mut stack = vec![root.to_path_buf()];
    while let Some(dir) = stack.pop() {
        let entries = match fs::read_dir(&dir) {
            Ok(e) => e,
            Err(_) => continue,
        };
        for entry in entries.flatten() {
            let Ok(meta) = fs::symlink_metadata(entry.path()) else {
                continue;
            };
            if meta.file_type().is_dir() {
                stack.push(entry.path());
            } else if meta.file_type().is_file() {
                total = total.saturating_add(meta.len());
            }
        }
    }
    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_dir(tag: &str) -> PathBuf {
        let stamp = SystemTime::now().duration_since(UNIX_EPOCH).unwrap().as_nanos();
        let dir = std::env::temp_dir().join(format!("henka-store-{}-{tag}-{stamp}", std::process::id()));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn writes_reads_and_validates_store() {
        let dir = temp_dir("basic");
        let dir_text = dir.to_string_lossy().to_string();
        assert_eq!(read_store(&dir_text, "settings", None).unwrap(), None);
        write_store(&dir_text, "settings", r#"{"themeMode":"dark"}"#).unwrap();
        assert_eq!(read_store(&dir_text, "settings", None).unwrap().as_deref(), Some(r#"{"themeMode":"dark"}"#));
        assert_eq!(
            write_store(&dir_text, "settings", "not json").unwrap_err().code,
            "INVALID_INPUT"
        );
        assert_eq!(write_store(&dir_text, "../escape", "{}").unwrap_err().code, "INVALID_INPUT");
        assert_eq!(write_store(&dir_text, ".hidden", "{}").unwrap_err().code, "INVALID_INPUT");
        // Enforces read cap.
        assert_eq!(read_store(&dir_text, "settings", Some(4)).unwrap_err().code, "INVALID_INPUT");
        // No temporary files left behind.
        let names: Vec<_> = fs::read_dir(&dir).unwrap().map(|e| e.unwrap().file_name()).collect();
        assert_eq!(names, vec![std::ffi::OsString::from("settings.json")]);
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn removal_stays_inside_root() {
        let dir = temp_dir("remove");
        let root = dir.join("cache");
        let child = root.join("outputs/job/out.bin");
        fs::create_dir_all(child.parent().unwrap()).unwrap();
        fs::write(&child, b"hello").unwrap();
        let root_text = root.to_string_lossy().to_string();
        let child_text = child.to_string_lossy().to_string();
        assert_eq!(dir_size(&root_text).unwrap(), 5);
        assert!(remove_within(&root_text, &root_text).is_err());
        assert!(remove_within(&root_text, &child_text).unwrap());
        assert!(!remove_within(&root_text, &child_text).unwrap());
        assert_eq!(dir_size(&root_text).unwrap(), 0);
        let outside = format!("{root_text}/../outside.txt");
        assert!(remove_within(&root_text, &outside).is_err());
        let sibling = format!("{root_text}-evil/x");
        assert!(remove_within(&root_text, &sibling).is_err());
        // Directory removal.
        let outputs = root.join("outputs").to_string_lossy().to_string();
        assert!(remove_within(&root_text, &outputs).unwrap());
        assert!(!root.join("outputs").exists());
        let _ = fs::remove_dir_all(&dir);
    }
}
