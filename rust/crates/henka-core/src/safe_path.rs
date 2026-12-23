use std::path::{Component, Path, PathBuf};

/// Validate an archive entry path. Returns a normalized relative path using `/` separators.
/// Rejects absolute paths, drive prefixes, `..` traversal, NUL bytes, and empty names.
pub fn safe_archive_path(raw: &str) -> Option<String> {
    if raw.is_empty() || raw.len() > 4096 || raw.contains('\0') {
        return None;
    }
    let normalized = raw.replace('\\', "/");
    if normalized.starts_with('/') {
        return None;
    }
    // Reject Windows drive prefixes such as "C:" or "C:/".
    let bytes = normalized.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        return None;
    }
    let mut parts: Vec<&str> = Vec::new();
    for part in normalized.split('/') {
        match part {
            "" | "." => continue,
            ".." => return None,
            p if p.trim().is_empty() => return None,
            p => parts.push(p),
        }
    }
    if parts.is_empty() {
        return None;
    }
    Some(parts.join("/"))
}

/// Sanitize a user-supplied file name (without directories) for use as an output name.
/// Keeps Unicode letters, digits, spaces, dots, dashes, underscores, and parentheses.
pub fn sanitize_file_stem(name: &str, fallback: &str) -> String {
    let stem: String = name
        .chars()
        .filter(|c| {
            !c.is_control()
                && !matches!(c, '/' | '\\' | ':' | '*' | '?' | '"' | '<' | '>' | '|' | '\0')
        })
        .collect();
    let trimmed = stem.trim().trim_matches('.').trim();
    // Avoid hidden files and reserved Windows device names.
    let upper = trimmed.to_ascii_uppercase();
    let reserved = ["CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9"];
    let base = if trimmed.is_empty() || reserved.contains(&upper.as_str()) {
        fallback
    } else {
        trimmed
    };
    // Respect the common 255-byte filesystem name limit using chars (conservative for UTF-8).
    let mut out = String::new();
    for ch in base.chars() {
        if out.len() + ch.len_utf8() > 180 {
            break;
        }
        out.push(ch);
    }
    if out.is_empty() {
        fallback.to_string()
    } else {
        out
    }
}

/// Convert a normalized archive path (using `/`) into a relative PathBuf. The caller must
/// have already validated it with `safe_archive_path`.
pub fn relative_from_safe(normalized: &str) -> PathBuf {
    let mut path = PathBuf::new();
    for part in normalized.split('/') {
        if !part.is_empty() && part != "." && part != ".." {
            path.push(part);
        }
    }
    path
}

/// Check that `candidate` is lexically inside `root` (without touching the filesystem).
pub fn is_inside(root: &Path, candidate: &Path) -> bool {
    let mut depth = 0usize;
    let root_components: Vec<Component<'_>> = root.components().collect();
    let candidate_components: Vec<Component<'_>> = candidate.components().collect();
    if candidate_components.len() < root_components.len() {
        return false;
    }
    for (a, b) in root_components.iter().zip(candidate_components.iter()) {
        if a != b {
            return false;
        }
    }
    for comp in &candidate_components[root_components.len()..] {
        match comp {
            Component::ParentDir => {
                if depth == 0 {
                    return false;
                }
                depth -= 1;
            }
            Component::CurDir => {}
            _ => depth += 1,
        }
    }
    let _ = candidate_components;
    true
}

/// Choose a non-existing output path by appending ` (2)`, ` (3)`, ... before the extension.
/// The base path itself is returned when free.
pub fn unique_path(base: &Path) -> PathBuf {
    if !base.exists() {
        return base.to_path_buf();
    }
    let parent = base.parent().unwrap_or_else(|| Path::new("."));
    let stem = base
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("output");
    let ext = base.extension().and_then(|s| s.to_str());
    for n in 2..=9999 {
        let name = match ext {
            Some(e) => format!("{stem} ({n}).{e}"),
            None => format!("{stem} ({n})"),
        };
        let candidate = parent.join(name);
        if !candidate.exists() {
            return candidate;
        }
    }
    parent.join(format!("{stem} (overflow).{}.tmp", std::process::id()))
}

/// A sibling temporary path in the same directory as `output`, hiding dot-files and including
/// the process id to avoid collisions between concurrent jobs.
pub fn temp_sibling(output: &Path) -> PathBuf {
    let parent = output.parent().unwrap_or_else(|| Path::new("."));
    let name = output
        .file_name()
        .and_then(|s| s.to_str())
        .unwrap_or("henka-output");
    parent.join(format!(".{name}.{}.part", std::process::id()))
}

/// Rename a completed temporary file to its final path, refusing to overwrite. Falls back to
/// copy+remove across filesystems. On failure the temporary file is removed.
pub fn commit_temp(temp: &Path, output: &Path) -> std::io::Result<()> {
    if output.exists() {
        let _ = std::fs::remove_file(temp);
        return Err(std::io::Error::new(
            std::io::ErrorKind::AlreadyExists,
            format!("Refusing to overwrite {}", output.display()),
        ));
    }
    match std::fs::rename(temp, output) {
        Ok(()) => Ok(()),
        Err(rename_err) => {
            // Cross-device rename: copy to a second temporary file next to the destination.
            let staging = temp_sibling(output);
            let copy_result = (|| -> std::io::Result<()> {
                std::fs::copy(temp, &staging)?;
                std::fs::rename(&staging, output)?;
                Ok(())
            })();
            let _ = std::fs::remove_file(temp);
            if copy_result.is_err() {
                let _ = std::fs::remove_file(&staging);
                return Err(rename_err);
            }
            Ok(())
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_traversal_and_absolute() {
        assert!(safe_archive_path("../etc/passwd").is_none());
        assert!(safe_archive_path("a/../../b").is_none());
        assert!(safe_archive_path("/etc/passwd").is_none());
        assert!(safe_archive_path("C:/Windows/win.ini").is_none());
        assert!(safe_archive_path("a\\..\\..\\b").is_none());
        assert!(safe_archive_path("").is_none());
        assert!(safe_archive_path("file\0name").is_none());
        assert!(safe_archive_path("./").is_none());
    }

    #[test]
    fn accepts_normal_paths() {
        assert_eq!(safe_archive_path("dir/sub/file.txt").as_deref(), Some("dir/sub/file.txt"));
        assert_eq!(safe_archive_path("./a//b.txt").as_deref(), Some("a/b.txt"));
        assert_eq!(safe_archive_path("a\\b.txt").as_deref(), Some("a/b.txt"));
        assert_eq!(safe_archive_path("日本語/ファイル.txt").as_deref(), Some("日本語/ファイル.txt"));
    }

    #[test]
    fn sanitizes_stems() {
        assert_eq!(sanitize_file_stem("  ..report:final?.  ", "output"), "reportfinal");
        assert_eq!(sanitize_file_stem("", "output"), "output");
        assert_eq!(sanitize_file_stem("CON", "output"), "output");
        assert_eq!(sanitize_file_stem(".hidden", "output"), "hidden");
    }

    #[test]
    fn inside_check() {
        assert!(is_inside(Path::new("/tmp/out"), Path::new("/tmp/out/a/b.txt")));
        assert!(!is_inside(Path::new("/tmp/out"), Path::new("/tmp/outside/a.txt")));
        assert!(!is_inside(Path::new("/tmp/out"), Path::new("/tmp/out/../outside/x")));
    }
}
