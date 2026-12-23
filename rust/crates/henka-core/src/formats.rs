/// Central registry of format identifiers, labels, categories, MIME types, and extensions.
/// The identifiers are the wire format between Rust, Kotlin, history, and the planner.
#[derive(Debug, Clone, Copy)]
pub struct FormatSpec {
    pub id: &'static str,
    pub label: &'static str,
    pub category: &'static str,
    pub mime: &'static str,
    pub extensions: &'static [&'static str],
    /// In product scope for at least detection + preview or conversion.
    pub in_scope: bool,
}

pub const FORMATS: &[FormatSpec] = &[
    // Images
    FormatSpec { id: "jpg", label: "JPG", category: "image", mime: "image/jpeg", extensions: &["jpg", "jpeg", "jpe", "jfif"], in_scope: true },
    FormatSpec { id: "png", label: "PNG", category: "image", mime: "image/png", extensions: &["png"], in_scope: true },
    FormatSpec { id: "webp", label: "WebP", category: "image", mime: "image/webp", extensions: &["webp"], in_scope: true },
    FormatSpec { id: "bmp", label: "BMP", category: "image", mime: "image/bmp", extensions: &["bmp", "dib"], in_scope: true },
    FormatSpec { id: "gif", label: "GIF", category: "image", mime: "image/gif", extensions: &["gif"], in_scope: true },
    FormatSpec { id: "tiff", label: "TIFF", category: "image", mime: "image/tiff", extensions: &["tif", "tiff"], in_scope: true },
    FormatSpec { id: "ico", label: "ICO", category: "image", mime: "image/x-icon", extensions: &["ico"], in_scope: true },
    FormatSpec { id: "heic", label: "HEIC / HEIF", category: "image", mime: "image/heic", extensions: &["heic", "heif", "hif"], in_scope: true },
    FormatSpec { id: "avif", label: "AVIF", category: "image", mime: "image/avif", extensions: &["avif"], in_scope: false },
    // Documents
    FormatSpec { id: "pdf", label: "PDF", category: "document", mime: "application/pdf", extensions: &["pdf"], in_scope: true },
    FormatSpec { id: "docx", label: "DOCX", category: "document", mime: "application/vnd.openxmlformats-officedocument.wordprocessingml.document", extensions: &["docx"], in_scope: false },
    FormatSpec { id: "doc", label: "DOC", category: "document", mime: "application/msword", extensions: &["doc"], in_scope: false },
    FormatSpec { id: "txt", label: "TXT", category: "document", mime: "text/plain", extensions: &["txt", "text", "log"], in_scope: true },
    FormatSpec { id: "rtf", label: "RTF", category: "document", mime: "application/rtf", extensions: &["rtf"], in_scope: false },
    FormatSpec { id: "odt", label: "ODT", category: "document", mime: "application/vnd.oasis.opendocument.text", extensions: &["odt"], in_scope: false },
    FormatSpec { id: "html", label: "HTML", category: "document", mime: "text/html", extensions: &["html", "htm"], in_scope: true },
    FormatSpec { id: "epub", label: "EPUB", category: "document", mime: "application/epub+zip", extensions: &["epub"], in_scope: false },
    FormatSpec { id: "md", label: "Markdown", category: "document", mime: "text/markdown", extensions: &["md", "markdown", "mdown"], in_scope: true },
    FormatSpec { id: "xlsx", label: "XLSX", category: "document", mime: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", extensions: &["xlsx", "xlsm"], in_scope: true },
    FormatSpec { id: "xls", label: "XLS", category: "document", mime: "application/vnd.ms-excel", extensions: &["xls"], in_scope: true },
    FormatSpec { id: "csv", label: "CSV", category: "document", mime: "text/csv", extensions: &["csv", "tsv"], in_scope: true },
    FormatSpec { id: "pptx", label: "PPTX", category: "document", mime: "application/vnd.openxmlformats-officedocument.presentationml.presentation", extensions: &["pptx"], in_scope: false },
    FormatSpec { id: "ppt", label: "PPT", category: "document", mime: "application/vnd.ms-powerpoint", extensions: &["ppt"], in_scope: false },
    // Audio
    FormatSpec { id: "mp3", label: "MP3", category: "audio", mime: "audio/mpeg", extensions: &["mp3"], in_scope: true },
    FormatSpec { id: "wav", label: "WAV", category: "audio", mime: "audio/wav", extensions: &["wav"], in_scope: true },
    FormatSpec { id: "flac", label: "FLAC", category: "audio", mime: "audio/flac", extensions: &["flac"], in_scope: true },
    FormatSpec { id: "aac", label: "AAC", category: "audio", mime: "audio/aac", extensions: &["aac"], in_scope: true },
    FormatSpec { id: "m4a", label: "M4A", category: "audio", mime: "audio/mp4", extensions: &["m4a"], in_scope: true },
    FormatSpec { id: "ogg", label: "OGG", category: "audio", mime: "audio/ogg", extensions: &["ogg", "oga"], in_scope: true },
    FormatSpec { id: "opus", label: "OPUS", category: "audio", mime: "audio/opus", extensions: &["opus"], in_scope: true },
    FormatSpec { id: "wma", label: "WMA", category: "audio", mime: "audio/x-ms-wma", extensions: &["wma"], in_scope: true },
    FormatSpec { id: "aiff", label: "AIFF", category: "audio", mime: "audio/aiff", extensions: &["aiff", "aif", "aifc"], in_scope: true },
    FormatSpec { id: "alac", label: "ALAC", category: "audio", mime: "audio/mp4", extensions: &["m4a"], in_scope: true },
    // Video
    FormatSpec { id: "mp4", label: "MP4", category: "video", mime: "video/mp4", extensions: &["mp4", "m4v"], in_scope: true },
    FormatSpec { id: "mkv", label: "MKV", category: "video", mime: "video/x-matroska", extensions: &["mkv"], in_scope: true },
    FormatSpec { id: "mov", label: "MOV", category: "video", mime: "video/quicktime", extensions: &["mov", "qt"], in_scope: true },
    FormatSpec { id: "avi", label: "AVI", category: "video", mime: "video/x-msvideo", extensions: &["avi"], in_scope: true },
    FormatSpec { id: "webm", label: "WebM", category: "video", mime: "video/webm", extensions: &["webm"], in_scope: true },
    FormatSpec { id: "wmv", label: "WMV", category: "video", mime: "video/x-ms-wmv", extensions: &["wmv"], in_scope: true },
    FormatSpec { id: "flv", label: "FLV", category: "video", mime: "video/x-flv", extensions: &["flv"], in_scope: true },
    FormatSpec { id: "3gp", label: "3GP", category: "video", mime: "video/3gpp", extensions: &["3gp", "3gpp", "3g2"], in_scope: true },
    // Archives
    FormatSpec { id: "zip", label: "ZIP", category: "archive", mime: "application/zip", extensions: &["zip"], in_scope: true },
    FormatSpec { id: "7z", label: "7Z", category: "archive", mime: "application/x-7z-compressed", extensions: &["7z"], in_scope: true },
    FormatSpec { id: "tar", label: "TAR", category: "archive", mime: "application/x-tar", extensions: &["tar"], in_scope: true },
    FormatSpec { id: "gz", label: "GZ", category: "archive", mime: "application/gzip", extensions: &["gz"], in_scope: true },
    FormatSpec { id: "tgz", label: "TGZ", category: "archive", mime: "application/gzip", extensions: &["tgz", "tar.gz"], in_scope: true },
];

pub fn spec(id: &str) -> Option<&'static FormatSpec> {
    FORMATS.iter().find(|f| f.id == id)
}

pub fn label(id: &str) -> &'static str {
    spec(id).map(|f| f.label).unwrap_or("Unknown")
}

pub fn category(id: &str) -> &'static str {
    spec(id).map(|f| f.category).unwrap_or("unsupported")
}

pub fn mime(id: &str) -> &'static str {
    spec(id).map(|f| f.mime).unwrap_or("application/octet-stream")
}

pub fn normalize_id(id: &str) -> String {
    let lower = id.trim().to_ascii_lowercase();
    match lower.as_str() {
        "jpeg" | "jpe" | "jfif" => "jpg".into(),
        "tif" => "tiff".into(),
        "heif" | "hif" => "heic".into(),
        "htm" => "html".into(),
        "markdown" | "mdown" => "md".into(),
        "oga" => "ogg".into(),
        "aif" | "aifc" => "aiff".into(),
        "m4v" => "mp4".into(),
        "3gpp" | "3g2" => "3gp".into(),
        "tar.gz" => "tgz".into(),
        other => other,
    }
    .to_string()
}

/// Infer a hint format from a filename extension. This is only a hint: actual
/// identification is performed from file contents by `detect`.
pub fn from_extension(name: &str) -> Option<&'static str> {
    let lower = name.to_ascii_lowercase();
    if lower.ends_with(".tar.gz") {
        return Some("tgz");
    }
    let ext = lower.rsplit('.').next()?;
    FORMATS
        .iter()
        .find(|f| f.extensions.iter().any(|e| *e == ext))
        .map(|f| f.id)
}

/// Default output file extension for a conversion target.
pub fn output_extension(output_format: &str) -> &'static str {
    match output_format {
        "jpg" => "jpg",
        "png" => "png",
        "webp" => "webp",
        "bmp" => "bmp",
        "gif" => "gif",
        "tiff" => "tiff",
        "ico" => "ico",
        "avif" => "avif",
        "pdf" => "pdf",
        "html" => "html",
        "txt" => "txt",
        "csv" => "csv",
        "xlsx" => "xlsx",
        "mp3" => "mp3",
        "wav" => "wav",
        "flac" => "flac",
        "m4a" => "m4a",
        "ogg" => "ogg",
        "opus" => "opus",
        "mp4" => "mp4",
        "webm" => "webm",
        "zip" => "zip",
        "tar" => "tar",
        "tgz" => "tgz",
        "extract" => "",
        _ => "bin",
    }
}

pub fn output_label(output_format: &str) -> &'static str {
    match output_format {
        "extract" => "Extract files",
        "tgz" => "TAR.GZ archive",
        "zip" => "ZIP archive",
        "tar" => "TAR archive",
        "m4a" => "M4A (AAC)",
        "ogg" => "OGG (Vorbis)",
        "opus" => "OPUS",
        other => label(other),
    }
}
