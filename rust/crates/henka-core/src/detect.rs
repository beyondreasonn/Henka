use crate::error::CoreResult;
use crate::formats::{self, spec};
use crate::model::DetectedFile;
use crate::util::is_probably_text;
use std::fs::File;
use std::io::{Cursor, Read};
use std::path::Path;

const PREFIX_LIMIT: u64 = 1024 * 1024;

fn extension_of(name: &str) -> String {
    let lower = name.to_ascii_lowercase();
    if lower.ends_with(".tar.gz") {
        return "tgz".into();
    }
    lower
        .rsplit_once('.')
        .map(|(_, ext)| ext.to_string())
        .unwrap_or_default()
}


fn build(
    id: &str,
    confidence: &str,
    size: u64,
    animated: bool,
    pages: u32,
    warnings: Vec<String>,
    extra_limitations: Vec<String>,
) -> DetectedFile {
    let Some(s) = spec(id) else {
        return DetectedFile::unsupported(
            size,
            vec![format!("Internal format identifier '{id}' is not registered.")],
        );
    };
    let mut limitations = extra_limitations;
    if !s.in_scope {
        limitations.push(format!(
            "{} is identified, but conversion for this format is not enabled in this build.",
            s.label
        ));
    }
    DetectedFile {
        format: s.id.into(),
        label: s.label.into(),
        category: s.category.into(),
        mime: s.mime.into(),
        confidence: confidence.into(),
        size_bytes: size,
        supported: s.in_scope,
        animated,
        pages: pages.max(1),
        warnings,
        limitations,
    }
}

fn contains(haystack: &[u8], needle: &[u8]) -> bool {
    if needle.is_empty() || needle.len() > haystack.len() {
        return false;
    }
    haystack.windows(needle.len()).any(|w| w == needle)
}


fn utf16le_contains(haystack: &[u8], ascii: &str) -> bool {
    let encoded: Vec<u8> = ascii.bytes().flat_map(|b| [b, 0]).collect();
    contains(haystack, &encoded)
}

fn png_is_apng(bytes: &[u8]) -> bool {
    if bytes.len() < 8 || &bytes[..8] != b"\x89PNG\r\n\x1a\n" {
        return false;
    }
    let mut pos = 8usize;
    while pos + 12 <= bytes.len() {
        let len = u32::from_be_bytes([bytes[pos], bytes[pos + 1], bytes[pos + 2], bytes[pos + 3]]) as usize;
        let kind = &bytes[pos + 4..pos + 8];
        if kind == b"acTL" {
            return true;
        }
        if kind == b"IDAT" {
            return false;
        }
        let Some(next) = pos.checked_add(12).and_then(|v| v.checked_add(len)) else {
            break;
        };
        if next <= pos {
            break;
        }
        pos = next;
    }
    false
}

fn webp_is_animated(bytes: &[u8]) -> bool {
    // RIFF....WEBPVP8X <size> <flags> ...
    if bytes.len() >= 21 && &bytes[12..16] == b"VP8X" {
        return bytes[20] & 0x02 != 0;
    }
    contains(bytes, b"ANIM") && contains(bytes, b"ANMF")
}

fn gif_is_animated(bytes: &[u8]) -> bool {
    let mut options = gif::DecodeOptions::new();
    options.set_color_output(gif::ColorOutput::Indexed);
    if let Ok(mut decoder) = options.read_info(Cursor::new(bytes)) {
        let mut frames = 0u32;
        while let Ok(Some(_frame)) = decoder.read_next_frame() {
            frames += 1;
            if frames > 1 {
                return true;
            }
        }
        return false;
    }
    contains(bytes, b"NETSCAPE2.0") || contains(bytes, b"ANIMEXTS1.0")
}

fn tiff_page_count(bytes: &[u8]) -> u32 {
    if bytes.len() < 8 {
        return 1;
    }
    let le = &bytes[..2] == b"II";
    let be = &bytes[..2] == b"MM";
    if !le && !be {
        return 1;
    }
    let read_u16 = |off: usize| -> Option<u16> {
        let b = bytes.get(off..off + 2)?;
        Some(if le { u16::from_le_bytes([b[0], b[1]]) } else { u16::from_be_bytes([b[0], b[1]]) })
    };
    let read_u32 = |off: usize| -> Option<u32> {
        let b = bytes.get(off..off + 4)?;
        Some(if le { u32::from_le_bytes([b[0], b[1], b[2], b[3]]) } else { u32::from_be_bytes([b[0], b[1], b[2], b[3]]) })
    };
    if read_u16(2) != Some(42) {
        return 1;
    }
    let mut offset = read_u32(4).unwrap_or(0) as usize;
    let mut pages = 0u32;
    let mut seen = Vec::new();
    while offset != 0 && offset + 2 <= bytes.len() && pages < 4096 {
        if seen.contains(&offset) {
            break;
        }
        seen.push(offset);
        let Some(count) = read_u16(offset) else { break };
        pages += 1;
        let next_pos = offset + 2 + (count as usize) * 12;
        let Some(next) = read_u32(next_pos) else { break };
        offset = next as usize;
    }
    pages.max(1)
}

fn zip_refine(path: &Path, hint: &str) -> Option<DetectedFile> {
    let file = File::open(path).ok()?;
    let mut archive = zip::ZipArchive::new(file).ok()?;
    let names: Vec<String> = (0..archive.len())
        .filter_map(|i| archive.by_index_raw(i).ok().and_then(|f| f.name().ok().map(|n| n.into_owned())))
        .collect();
    let has = |needle: &str| names.iter().any(|n| n == needle);
    if has("[Content_Types].xml") {
        if has("word/document.xml") {
            return Some(build("docx", "high", 0, false, 1, Vec::new(), Vec::new()));
        }
        if has("xl/workbook.xml") {
            return Some(build("xlsx", "high", 0, false, 1, Vec::new(), Vec::new()));
        }
        if has("ppt/presentation.xml") {
            return Some(build("pptx", "high", 0, false, 1, Vec::new(), Vec::new()));
        }
    }
    if has("mimetype") {
        if let Ok(mut entry) = archive.by_name("mimetype") {
            let mut mime = String::new();
            let _ = entry.take(128).read_to_string(&mut mime);
            let mime = mime.trim();
            if mime == "application/epub+zip" {
                return Some(build("epub", "high", 0, false, 1, Vec::new(), Vec::new()));
            }
            if mime == "application/vnd.oasis.opendocument.text" {
                return Some(build("odt", "high", 0, false, 1, Vec::new(), Vec::new()));
            }
        }
    }
    let _ = hint;
    Some(build("zip", "high", 0, false, 1, Vec::new(), Vec::new()))
}

fn ftyp_brands(bytes: &[u8]) -> Vec<String> {
    let mut brands = Vec::new();
    if bytes.len() < 12 {
        return brands;
    }
    for chunk in bytes[8..bytes.len().min(256)].chunks_exact(4) {
        if let Ok(s) = std::str::from_utf8(chunk) {
            let t = s.trim();
            if !t.is_empty() {
                brands.push(t.to_ascii_lowercase());
            }
        }
    }
    brands
}

fn detect_ftyp(bytes: &[u8], hint: &str, ext: &str) -> Option<DetectedFile> {
    if bytes.len() < 12 || &bytes[4..8] != b"ftyp" {
        return None;
    }
    let brands = ftyp_brands(bytes);
    let has = |b: &str| brands.iter().any(|x| x == b);
    let prefix_has = |needle: &[u8]| contains(&bytes[..bytes.len().min(128 * 1024)], needle);

    if has("heic") || has("heix") || has("hevc") || has("hevx") || has("heim") || has("heis") || has("hevm") || has("hevs") || has("heif") {
        return Some(build("heic", "high", 0, false, 1, Vec::new(), Vec::new()));
    }
    if has("avif") || has("avis") {
        let animated = has("avis");
        return Some(build("avif", "high", 0, animated, 1, Vec::new(), Vec::new()));
    }
    if has("mif1") || has("msf1") {
        if prefix_has(b"av01") || prefix_has(b"avif") {
            return Some(build("avif", "medium", 0, false, 1, Vec::new(), Vec::new()));
        }
        return Some(build("heic", "high", 0, false, 1, Vec::new(), Vec::new()));
    }
    if has("m4a ") || has("m4a") || has("m4b") {
        if prefix_has(b"alac") || ext == "alac" {
            return Some(build("alac", "medium", 0, false, 1, Vec::new(), Vec::new()));
        }
        return Some(build("m4a", "high", 0, false, 1, Vec::new(), Vec::new()));
    }
    if has("qt") {
        // "qt  " trimmed is "qt".
        return Some(build("mov", "high", 0, false, 1, Vec::new(), Vec::new()));
    }
    if brands.iter().any(|b| b.starts_with("3gp") || b.starts_with("3g2")) {
        return Some(build("3gp", "high", 0, false, 1, Vec::new(), Vec::new()));
    }
    if hint == "alac" || prefix_has(b"alac") {
        return Some(build("alac", "medium", 0, false, 1, Vec::new(), Vec::new()));
    }
    if ext == "m4a" || hint == "m4a" || hint == "aac" {
        return Some(build("m4a", "medium", 0, false, 1, Vec::new(), Vec::new()));
    }
    Some(build("mp4", "high", 0, false, 1, Vec::new(), Vec::new()))
}

fn is_adts(bytes: &[u8]) -> bool {
    bytes.len() >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xF6) == 0xF0
}

fn is_mpeg_audio_frame(bytes: &[u8]) -> bool {
    bytes.len() >= 2 && bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 && (bytes[1] & 0x06) != 0
}

fn detect_audio_mpeg(bytes: &[u8], ext: &str) -> Option<&'static str> {
    let mut slice = bytes;
    if bytes.starts_with(b"ID3") && bytes.len() >= 10 {
        let size = ((bytes[6] as usize & 0x7F) << 21)
            | ((bytes[7] as usize & 0x7F) << 14)
            | ((bytes[8] as usize & 0x7F) << 7)
            | (bytes[9] as usize & 0x7F);
        let skip = 10usize.saturating_add(size);
        if skip < bytes.len() {
            slice = &bytes[skip..];
        }
    }
    if ext == "aac" && (is_adts(slice) || is_adts(bytes)) {
        return Some("aac");
    }
    if is_mpeg_audio_frame(slice) {
        return Some("mp3");
    }
    if slice.len() >= 2 && slice[0] == 0xFF && (slice[1] & 0xF6) == 0xF0 {
        return Some("aac");
    }
    if bytes.starts_with(b"ID3") {
        return Some(if ext == "aac" { "aac" } else { "mp3" });
    }
    None
}

fn classify_text(bytes: &[u8], hint: &str, ext: &str) -> (&'static str, &'static str, Vec<String>) {
    let sample = &bytes[..bytes.len().min(8192)];
    let text = String::from_utf8_lossy(sample);
    let trimmed = text.trim_start_matches('\u{feff}').trim_start();
    let lower = trimmed.to_ascii_lowercase();
    let mut warnings = Vec::new();

    let html_markers = [
        "<!doctype html", "<html", "<head", "<body", "<div", "<p>", "<h1", "<h2", "<script", "<table", "<article", "<main",
    ];
    let marker_hits = html_markers.iter().filter(|m| lower.contains(**m)).count();
    if lower.starts_with("<!doctype html") || lower.starts_with("<html") || marker_hits >= 2 {
        return ("html", "high", warnings);
    }
    if matches!(hint, "html") && marker_hits >= 1 {
        return ("html", "medium", warnings);
    }
    if hint == "md" || hint == "markdown" {
        warnings.push("Markdown is a text format; identification uses the file extension and text heuristic.".into());
        return ("md", "medium", warnings);
    }
    if hint == "csv" {
        warnings.push("CSV has no signature; identification uses the .csv extension and text heuristic.".into());
        return ("csv", "medium", warnings);
    }
    if ext == "tsv" {
        warnings.push("TSV is handled as CSV when converted to XLSX.".into());
        return ("csv", "medium", warnings);
    }
    if hint == "html" {
        warnings.push("HTML has no reliable signature; identification uses the .html extension.".into());
        return ("html", "medium", warnings);
    }
    ("txt", "medium", warnings)
}

/// Identify a file from its contents, using the display name only as a tie-breaker for
/// formats without a reliable signature (Markdown, CSV, ASF audio/video, M4A/ALAC).
pub fn detect_file(path: &Path, display_name: Option<&str>) -> DetectedFile {
    let name = display_name.unwrap_or_else(|| {
        path.file_name().and_then(|s| s.to_str()).unwrap_or("file")
    });
    let ext = extension_of(name);
    let hint = formats::from_extension(name).unwrap_or("");
    let size = std::fs::metadata(path).map(|m| m.len()).unwrap_or(0);
    if size == 0 {
        return DetectedFile::unsupported(0, vec!["The file is empty.".into()]);
    }
    let mut file = match File::open(path) {
        Ok(f) => f,
        Err(e) => return DetectedFile::unsupported(size, vec![format!("Cannot open file: {e}")]),
    };
    let mut bytes = Vec::with_capacity(PREFIX_LIMIT.min(size) as usize);
    if let Err(e) = file.by_ref().take(PREFIX_LIMIT).read_to_end(&mut bytes) {
        return DetectedFile::unsupported(size, vec![format!("Cannot read file: {e}")]);
    }

    let native = |d: Option<DetectedFile>| d.map(|mut x| {
        x.size_bytes = size;
        x
    });

    // Signature-based formats first.
    let result: Option<DetectedFile> = if bytes.starts_with(b"%PDF-") {
        Some(build("pdf", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"\x89PNG\r\n\x1a\n") {
        let apng = png_is_apng(&bytes);
        let warnings = if apng {
            vec!["Animated PNG detected. Animated input can only be converted to GIF or WebP.".into()]
        } else {
            Vec::new()
        };
        Some(build("png", "high", size, apng, 1, warnings, Vec::new()))
    } else if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        Some(build("jpg", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"GIF87a") || bytes.starts_with(b"GIF89a") {
        let animated = gif_is_animated(&bytes);
        let warnings = if animated {
            vec!["Animated GIF detected. Animation is preserved when converting to GIF or WebP.".into()]
        } else {
            Vec::new()
        };
        Some(build("gif", "high", size, animated, 1, warnings, Vec::new()))
    } else if bytes.len() >= 2 && &bytes[..2] == b"BM" && bytes.len() >= 14 {
        Some(build("bmp", "medium", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"II*\0") || bytes.starts_with(b"MM\0*") {
        let pages = tiff_page_count(&bytes);
        let mut warnings = Vec::new();
        if pages > 1 {
            warnings.push(format!("Multi-page TIFF ({pages} pages) is not converted in this build."));
        }
        Some(build("tiff", "high", size, false, pages, warnings, Vec::new()))
    } else if bytes.starts_with(&[0x00, 0x00, 0x01, 0x00]) {
        Some(build("ico", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(&[0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1]) {
        let id = if utf16le_contains(&bytes, "WordDocument") {
            "doc"
        } else if utf16le_contains(&bytes, "PowerPoint Document") {
            "ppt"
        } else if utf16le_contains(&bytes, "Workbook") || utf16le_contains(&bytes, "Book") || ext == "xls" {
            "xls"
        } else {
            "unknown"
        };
        if id == "unknown" {
            Some(DetectedFile::unsupported(size, vec!["Unrecognised OLE compound document.".into()]))
        } else {
            Some(build(id, "high", size, false, 1, Vec::new(), Vec::new()))
        }
    } else if bytes.starts_with(b"{\\rtf") {
        Some(build("rtf", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"PK\x03\x04") || bytes.starts_with(b"PK\x05\x06") || bytes.starts_with(b"PK\x07\x08") {
        zip_refine(path, hint).map(|mut d| {
            d.size_bytes = size;
            d
        })
    } else if bytes.starts_with(&[0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) {
        Some(build("7z", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(&[0x1F, 0x8B]) {
        // Distinguish gzip-compressed tar from a plain gzip stream by peeking at the tar header.
        let mut decoded = Vec::new();
        let mut decoder = flate2::read::GzDecoder::new(Cursor::new(&bytes));
        let _ = decoder.by_ref().take(1024).read_to_end(&mut decoded);
        let is_tar = decoded.len() > 262 && &decoded[257..262] == b"ustar";
        let id = if is_tar { "tgz" } else { "gz" };
        Some(build(id, "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.len() > 262 && &bytes[257..262] == b"ustar" {
        Some(build("tar", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"Rar!\x1a\x07") {
        Some(DetectedFile::unsupported(size, vec!["RAR archives are not supported. Supported archives: ZIP, 7Z, TAR, GZ, TGZ.".into()]))
    } else if bytes.starts_with(&[0x28, 0xB5, 0x2F, 0xFD]) {
        Some(DetectedFile::unsupported(size, vec!["Zstandard (.zst) archives are not supported.".into()]))
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        let animated = webp_is_animated(&bytes);
        let warnings = if animated {
            vec!["Animated WebP detected. Animation is preserved when converting to GIF or WebP.".into()]
        } else {
            Vec::new()
        };
        Some(build("webp", "high", size, animated, 1, warnings, Vec::new()))
    } else if (bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WAVE")
        || (bytes.len() >= 12 && &bytes[0..4] == b"RF64" && &bytes[8..12] == b"WAVE")
    {
        Some(build("wav", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.len() >= 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"AVI " {
        Some(build("avi", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.len() >= 12 && &bytes[0..4] == b"FORM" && (&bytes[8..12] == b"AIFF" || &bytes[8..12] == b"AIFC") {
        Some(build("aiff", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"fLaC") {
        Some(build("flac", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"OggS") {
        let head = &bytes[..bytes.len().min(128)];
        let id = if contains(head, b"OpusHead") {
            "opus"
        } else if contains(head, b"\x7fFLAC") {
            "flac"
        } else {
            "ogg"
        };
        Some(build(id, "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.len() >= 16 && bytes[..16] == [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11, 0xA6, 0xD9, 0x00, 0xAA, 0x00, 0x62, 0xCE, 0x6C] {
        let id = if hint == "wma" || ext == "wma" { "wma" } else { "wmv" };
        Some(build(id, "medium", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"FLV\x01") {
        Some(build("flv", "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
        let head = &bytes[..bytes.len().min(256)];
        let id = if contains(head, b"webm") { "webm" } else { "mkv" };
        Some(build(id, "high", size, false, 1, Vec::new(), Vec::new()))
    } else if bytes.starts_with(b"MThd") {
        Some(DetectedFile::unsupported(size, vec!["MIDI sequences are outside Henka's supported categories.".into()]))
    } else if bytes.len() >= 12 && &bytes[4..8] == b"ftyp" {
        // `detect_ftyp` does not know the file size; pass it through `native` so every
        // ISO-BMFF format (HEIC, AVIF, MP4, M4A, MOV) reports the real byte count.
        native(detect_ftyp(&bytes, hint, &ext))
    } else {
        native(None)
    };

    if let Some(found) = result {
        // Mismatch warning when the extension strongly contradicts the detected format.
        if let Some(h) = formats::from_extension(name) {
            let compatible = h == found.format
                || (h == "heic" && found.format == "heic")
                || (h == "jpg" && found.format == "jpg")
                || (h == "md" && found.format == "txt")
                || (h == "txt" && found.format == "html")
                || (h == "csv" && found.format == "txt")
                || (h == "tgz" && found.format == "gz")
                || (h == "tgz" && found.format == "tar")
                || (h == "gz" && found.format == "tgz")
                || (h == "mp4" && matches!(found.format.as_str(), "m4a" | "mov" | "3gp" | "alac"))
                || (h == "m4a" && matches!(found.format.as_str(), "mp4" | "alac"))
                || (h == "alac" && matches!(found.format.as_str(), "m4a" | "mp4"))
                || (h == "zip" && matches!(found.format.as_str(), "docx" | "xlsx" | "pptx" | "odt" | "epub"))
                || (h == "wmv" && found.format == "wma")
                || (h == "wma" && found.format == "wmv")
                || (h == "aac" && found.format == "m4a")
                || (h == "mp3" && found.format == "mp3")
                || (h == "unknown" || h.is_empty());
            if !compatible {
                let mut f = found;
                f.warnings.push(format!(
                    "Extension .{} does not match the detected content ({}); the content signature was trusted.",
                    ext, f.label
                ));
                return f;
            }
        }
        return found;
    }

    // Audio frames (MP3/AAC) need hinting for ambiguous sync words.
    if let Some(id) = detect_audio_mpeg(&bytes, &ext) {
        return build(id, "medium", size, false, 1, Vec::new(), Vec::new());
    }

    // Text heuristics last: only for content without a recognised binary signature.
    if is_probably_text(&bytes) {
        let (id, confidence, warnings) = classify_text(&bytes, hint, &ext);
        return build(id, confidence, size, false, 1, warnings, Vec::new());
    }

    DetectedFile::unsupported(
        size,
        vec!["The file signature is not recognised or is not supported.".into()],
    )
}

/// Convenience wrapper returning only the detected format id and category.
pub fn quick_format(path: &Path, display_name: Option<&str>) -> (String, String) {
    let d = detect_file(path, display_name);
    (d.format, d.category)
}

pub fn _silence_unused(_: CoreResult<()>) {}
