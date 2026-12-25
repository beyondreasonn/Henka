//! Output filename derivation and sanitisation, kept in Rust as part of the conversion rules.

/// Remove the last extension (and compound `.tar.gz` / `.tar.bz2`) to derive an output base name.
pub fn base_name(name: &str) -> String {
    let clean = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let lower = clean.to_ascii_lowercase();
    let cut = if lower.ends_with(".tar.gz") {
        clean.len().saturating_sub(7)
    } else if lower.ends_with(".tar.bz2") {
        clean.len().saturating_sub(8)
    } else {
        match clean.rfind('.') {
            Some(dot) if dot > 0 => dot,
            _ => clean.len(),
        }
    };
    let base = clean[..cut].trim().trim_end_matches(['.', ' ', '\t', '\n', '\r']);
    if base.is_empty() {
        "file".into()
    } else {
        base.to_string()
    }
}

/// Keep local cache names free of spaces, path separators and non-ASCII surprises.
pub fn sanitize_file_name(name: &str, fallback: &str) -> String {
    let leaf = name.rsplit(['/', '\\']).next().unwrap_or(name);
    let mapped: String = leaf
        .chars()
        .map(|ch| {
            if ch.is_ascii_alphanumeric() || matches!(ch, '.' | '_' | '-') {
                ch
            } else {
                '_'
            }
        })
        .collect();
    let mut cleaned = mapped.trim_matches(|c| matches!(c, '.' | '_' | ' ')).to_string();
    if cleaned.chars().count() > 120 {
        let skip = cleaned.chars().count() - 120;
        cleaned = cleaned.chars().skip(skip).collect();
    }
    if cleaned.is_empty() {
        fallback.to_string()
    } else {
        cleaned
    }
}

pub fn suggested_output_name(input_name: &str, output_format: &str, extension: &str) -> String {
    if output_format == "extract" {
        return format!("extracted_{}", sanitize_file_name(&base_name(input_name), "file"));
    }
    let base = base_name(input_name);
    let ext = if extension.is_empty() { output_format } else { extension };
    format!("{base}.{ext}")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn derives_base_names() {
        assert_eq!(base_name("holiday.photo.JPG"), "holiday.photo");
        assert_eq!(base_name("backup.tar.gz"), "backup");
        assert_eq!(base_name("backup.tar.bz2"), "backup");
        assert_eq!(base_name("archive.zip"), "archive");
        assert_eq!(base_name(".gitignore"), ".gitignore");
        assert_eq!(base_name("dir/sub/photo.png"), "photo");
        assert_eq!(base_name("C:\\docs\\report.pdf"), "report");
        assert_eq!(base_name("   "), "file");
    }

    #[test]
    fn sanitizes_local_names() {
        assert_eq!(sanitize_file_name("my photo (1).png", "file"), "my_photo__1_.png");
        assert_eq!(sanitize_file_name("../../evil/../x.sh", "file"), "x.sh");
        assert_eq!(sanitize_file_name("...", "file"), "file");
        assert_eq!(sanitize_file_name("", "output.jpg"), "output.jpg");
        let long = "a".repeat(150) + ".png";
        let out = sanitize_file_name(&long, "file");
        assert_eq!(out.chars().count(), 120);
        assert!(out.ends_with(".png"));
    }

    #[test]
    fn suggests_output_names() {
        assert_eq!(suggested_output_name("photo.png", "jpg", "jpg"), "photo.jpg");
        assert_eq!(suggested_output_name("bundle.tar.gz", "extract", ""), "extracted_bundle");
        assert_eq!(suggested_output_name("my file.mp4", "mp3", ""), "my file.mp3");
    }
}
