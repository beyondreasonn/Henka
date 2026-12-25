use crate::formats;
use crate::model::{PlanResult, PlanTarget};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct PlanOptions {
    pub animated: bool,
    pub lossless: bool,
    pub pages: u32,
    pub operation: Option<String>,
}

impl Default for PlanOptions {
    fn default() -> Self {
        Self {
            animated: false,
            lossless: false,
            pages: 1,
            operation: None,
        }
    }
}

pub const IMAGE_STILL_INPUTS: &[&str] = &["jpg", "png", "webp", "bmp", "gif", "tiff", "ico"];
pub const IMAGE_OUTPUTS: &[&str] = &["jpg", "png", "webp", "bmp", "gif", "tiff", "ico"];
pub const AUDIO_INPUTS: &[&str] = &["mp3", "wav", "flac", "aac", "m4a", "ogg", "opus", "wma", "aiff", "alac"];
pub const AUDIO_OUTPUTS: &[&str] = &["mp3", "wav", "flac", "m4a", "ogg", "opus"];
pub const VIDEO_INPUTS: &[&str] = &["mp4", "mkv", "mov", "avi", "webm", "wmv", "flv", "3gp"];
pub const VIDEO_OUTPUTS: &[&str] = &["mp4", "webm", "mkv"];
pub const ARCHIVE_INPUTS: &[&str] = &["zip", "7z", "tar", "gz", "tgz"];
pub const ARCHIVE_OUTPUTS: &[&str] = &["zip", "tar", "tgz", "extract"];

fn result(
    supported: bool,
    input_format: &str,
    output_format: &str,
    category: &str,
    engine: &str,
    reason: &str,
) -> PlanResult {
    PlanResult {
        supported,
        input_format: input_format.to_string(),
        output_format: output_format.to_string(),
        output_label: formats::output_label(output_format).to_string(),
        output_extension: formats::output_extension(output_format).to_string(),
        category: category.to_string(),
        engine: engine.to_string(),
        reason: reason.to_string(),
        limitations: Vec::new(),
    }
}

fn unsupported(input: &str, output: &str, category: &str, reason: String) -> PlanResult {
    let mut r = result(false, input, output, category, "none", &reason);
    r.output_label = formats::output_label(output).to_string();
    r.output_extension = if output == "extract" {
        String::new()
    } else {
        formats::output_extension(output).to_string()
    };
    r
}

fn image_limitations(input: &str, output: &str, animated: bool) -> Vec<String> {
    let mut notes = Vec::new();
    if animated {
        notes.push("Animated inputs are converted to animated GIF or WebP; animation is preserved.".into());
    }
    if input == "heic" {
        notes.push("HEIC/HEIF is decoded by the Android platform decoder (API 28+); output quality depends on the device decoder.".into());
    }
    if input == "tiff" {
        notes.push("Only single-page TIFF files are supported.".into());
    }
    if input == "ico" {
        notes.push("The largest frame of an ICO file is converted.".into());
    }
    if output == "ico" {
        notes.push("ICO is written as one image up to 256×256 pixels; larger images are downscaled.".into());
    }
    if output == "webp" && !animated {
        notes.push("WebP output uses lossless encoding when Lossless is enabled; otherwise FFmpeg's lossy libwebp encoder is used.".into());
    }
    if output == "gif" && !animated {
        notes.push("Still GIF output is limited to 256 colours.".into());
    }
    notes.push("EXIF metadata, including GPS location, is not copied to image output. Orientation is applied before conversion.".into());
    if matches!(output, "jpg" | "bmp") {
        notes.push("Transparency is flattened onto the chosen background colour (white by default).".into());
    }
    notes
}

fn plan_image(input: &str, output: &str, opts: &PlanOptions) -> PlanResult {
    if input == "avif" || output == "avif" {
        return unsupported(
            input,
            output,
            "image",
            "AVIF conversion is not enabled in this build: the selected pure-Rust image crate cannot decode AVIF, so AVIF inputs cannot be read and AVIF output cannot be verified. AVIF is detected for honesty only.".into(),
        );
    }
    if output == "pdf" {
        if input == "heic" {
            return unsupported(
                input,
                output,
                "image",
                "HEIC/HEIF to PDF is not enabled in this build; convert to JPG or PNG first, then to PDF.".into(),
            );
        }
        if !IMAGE_STILL_INPUTS.contains(&input) {
            return unsupported(input, output, "image", format!("{} input is not enabled for image conversion.", formats::label(input)));
        }
        if opts.animated {
            return unsupported(
                input,
                output,
                "image",
                "Animated images cannot be converted to PDF; choose a still image or convert to animated GIF/WebP.".into(),
            );
        }
        if input == "tiff" && opts.pages > 1 {
            return unsupported(
                input,
                output,
                "image",
                "Multi-page TIFF to PDF is not supported in this build; only single-page TIFF files can be converted.".into(),
            );
        }
        let mut r = result(
            true,
            input,
            output,
            "image",
            "rust",
            "Converted on-device by Henka's Rust engine: the image is embedded on a single PDF page.",
        );
        r.limitations.push("The page is sized to the image at 96 DPI (converted to PDF points) with no margins.".into());
        r.limitations.push("Image pixels are JPEG-compressed inside the PDF at the chosen quality (default 88).".into());
        r.limitations.push("EXIF metadata, including GPS location, is not copied; orientation is applied first.".into());
        if matches!(input, "png" | "gif" | "webp" | "bmp" | "tiff" | "ico") {
            r.limitations.push("Transparency is flattened onto the chosen background colour (white by default).".into());
        }
        if input == "gif" {
            r.limitations.push("Only the first frame of a GIF is placed in the PDF.".into());
        }
        return r;
    }
    if !IMAGE_OUTPUTS.contains(&output) {
        return unsupported(
            input,
            output,
            "image",
            format!("{} → {} is not an image conversion offered by Henka.", formats::label(input), formats::output_label(output)),
        );
    }
    if input == "tiff" && opts.pages > 1 {
        return unsupported(
            input,
            output,
            "image",
            "Multi-page TIFF is not supported in this build; only single-page TIFF files can be converted.".into(),
        );
    }
    if input == "heic" {
        if opts.animated {
            return unsupported(input, output, "image", "Animated HEIC/HEIF is not supported.".into());
        }
        let mut r = result(true, input, output, "image", "platform", "Android's platform ImageDecoder decodes HEIC/HEIF to a temporary PNG, then Henka converts it to the selected format.");
        r.limitations = image_limitations(input, output, false);
        return r;
    }
    if !IMAGE_STILL_INPUTS.contains(&input) {
        return unsupported(input, output, "image", format!("{} input is not enabled for image conversion.", formats::label(input)));
    }
    if opts.animated {
        if output == "gif" || output == "webp" {
            let mut r = result(true, input, output, "image", "media", "Animated conversion is performed on-device by FFmpegKit with libwebp/libwebp_anim.");
            r.limitations = image_limitations(input, output, true);
            return r;
        }
        return unsupported(
            input,
            output,
            "image",
            "Animated input can only be converted to animated GIF or WebP. Still-image output is blocked so frames are not silently dropped.".into(),
        );
    }
    if output == "webp" && !opts.lossless {
        let mut r = result(true, input, output, "image", "media", "Lossy WebP is encoded on-device by FFmpegKit's libwebp encoder.");
        r.limitations = image_limitations(input, output, false);
        return r;
    }
    let mut r = result(true, input, output, "image", "rust", "Converted on-device by Henka's Rust image engine.");
    r.limitations = image_limitations(input, output, false);
    r
}

fn plan_document(input: &str, output: &str) -> PlanResult {
    let mut plan = match (input, output) {
        ("txt", "html") => result(true, input, output, "document", "rust", "Plain text is wrapped in a styled, self-contained HTML document."),
        ("md", "html") => result(true, input, output, "document", "rust", "Markdown is rendered to a styled, self-contained HTML document by the Rust engine."),
        ("txt", "pdf") | ("md", "pdf") | ("html", "pdf") => {
            let mut r = result(true, input, output, "document", "webview", "Markdown/text is first prepared as self-contained HTML; PDF is produced by Android WebView's print engine.");
            r.limitations.push("PDF layout is rendered by Android WebView PrintDocumentAdapter; complex CSS, web fonts, and paged-media rules may be simplified.".into());
            r.limitations.push("For privacy, network loads and file access are disabled while rendering. External stylesheets, remote images, and linked local files are not loaded; inline CSS and data: images work.".into());
            r.limitations.push("If the device's WebView is missing or disabled, PDF rendering is unavailable on that device.".into());
            return r;
        }
        ("xlsx", "csv") | ("xls", "csv") => {
            let mut r = result(true, input, output, "document", "rust", "The first worksheet is exported to UTF-8 CSV by the Rust spreadsheet engine.");
            r.limitations.push("Only the first worksheet is exported; other sheets are ignored.".into());
            r.limitations.push("Formula cells are exported as their cached values.".into());
            r.limitations.push("Legacy .xls files are supported through the pure-Rust calamine reader; encrypted or unusual BIFF variants may fail.".into());
            return r;
        }
        ("csv", "xlsx") => {
            let mut r = result(true, input, output, "document", "rust", "CSV is converted to a modern .xlsx workbook by the pure-Rust spreadsheet engine.");
            r.limitations.push("The first row is treated as a header row and frozen; it remains ordinary cell text.".into());
            r.limitations.push("Cells that parse as finite numbers are stored as numbers; everything else is stored as text. Formulas are never executed or generated.".into());
            r.limitations.push("Delimiter is comma unless the file is .tsv, in which case tab is used.".into());
            return r;
        }
        ("pdf", _) => {
            return unsupported(input, output, "document", "PDF is view-only in this build; no PDF conversion targets are enabled.".into());
        }
        ("docx", _) | ("pptx", _) => {
            return unsupported(
                input,
                output,
                "document",
                format!(
                    "{} conversion is not enabled in this build. The candidate office-to-PDF engine did not pass its Phase 6 Android feasibility gate; only verified office pairs are offered.",
                    formats::label(input)
                ),
            );
        }
        _ => {
            return unsupported(
                input,
                output,
                "document",
                format!("{} → {} is not a document conversion offered by Henka.", formats::label(input), formats::output_label(output)),
            );
        }
    };
    if input == "csv" && output == "xlsx" {
        // limitations already populated above
    } else if input == "md" && output == "html" {
        plan.limitations.push("Raw HTML embedded in Markdown is escaped, not passed through, for safety.".into());
        plan.limitations.push("Images and links to external resources remain as references only; nothing is fetched.".into());
    } else if input == "txt" && output == "html" {
        plan.limitations.push("Text is HTML-escaped and line breaks are preserved.".into());
    }
    plan
}

fn media_notes(input: &str, output: &str) -> Vec<String> {
    let mut notes = Vec::new();
    notes.push("Converted on-device by FFmpegKit (LGPLv3 build); no network access is used.".into());
    if input == "wma" {
        notes.push("WMA decoding is provided by FFmpeg's native decoder; DRM-protected WMA files are not supported.".into());
    }
    if input == "alac" {
        notes.push("ALAC (Apple Lossless in M4A) is decoded by FFmpeg.".into());
    }
    if input == "aiff" {
        notes.push("AIFF/AIFC audio is decoded by FFmpeg.".into());
    }
    if output == "ogg" {
        notes.push("OGG output is encoded with the Vorbis encoder; choose OPUS for the Opus codec.".into());
    }
    if output == "opus" {
        notes.push("OPUS output is stored in an Ogg Opus container.".into());
    }
    if output == "m4a" {
        notes.push("M4A output is an MP4 container with AAC audio.".into());
    }
    notes
}

fn plan_audio(input: &str, output: &str) -> PlanResult {
    if !AUDIO_INPUTS.contains(&input) || !AUDIO_OUTPUTS.contains(&output) {
        return unsupported(
            input,
            output,
            "audio",
            format!("{} → {} is not an audio conversion offered by Henka.", formats::label(input), formats::output_label(output)),
        );
    }
    let mut r = result(
        true,
        input,
        output,
        "audio",
        "media",
        "Audio is decoded and re-encoded on-device by FFmpegKit using LGPL-compatible encoders.",
    );
    r.limitations = media_notes(input, output);
    if output == "mp3" {
        r.limitations.push("MP3 uses the LAME encoder included in FFmpegKit.".into());
    }
    r
}

fn plan_video(input: &str, output: &str) -> PlanResult {
    if !VIDEO_INPUTS.contains(&input) {
        return unsupported(input, output, "video", format!("{} input is not enabled for video conversion.", formats::label(input)));
    }
    if VIDEO_OUTPUTS.contains(&output) {
        let mut r = result(
            true,
            input,
            output,
            "video",
            "media",
            "Video is transcoded on-device by FFmpegKit; MP4 defaults to hardware H.264 when available with a software MPEG-4 fallback.",
        );
        r.limitations = media_notes(input, output);
        if output == "mp4" {
            r.limitations.push("Video codec: hardware H.264 (MediaCodec) by default, or software MPEG-4 Part 2. Audio defaults to AAC.".into());
            r.limitations.push("Hardware encoder availability and performance depend on the device's MediaCodec implementation.".into());
        }
        if output == "webm" {
            r.limitations.push("WebM uses VP8 video and Opus audio; software encoding is CPU-intensive and may be slow for long or high-resolution videos.".into());
        }
        if output == "mkv" {
            r.limitations.push("MKV uses MPEG-4 Part 2 video by default (or hardware H.264 when selected) with AAC or Opus audio.".into());
        }
        return r;
    }
    if AUDIO_OUTPUTS.contains(&output) {
        let mut r = result(
            true,
            input,
            output,
            "video",
            "media",
            "Audio is extracted from the first audio stream on-device by FFmpegKit; the video stream is discarded.",
        );
        r.limitations = media_notes(input, output);
        r.limitations.push("Only the first audio stream is extracted. If the file has no audio track, conversion fails.".into());
        return r;
    }
    unsupported(
        input,
        output,
        "video",
        format!("{} → {} is not a video conversion offered by Henka.", formats::label(input), formats::output_label(output)),
    )
}

fn plan_archive(input: &str, output: &str, opts: &PlanOptions) -> PlanResult {
    if !ARCHIVE_INPUTS.contains(&input) {
        return unsupported(input, output, "archive", format!("{} input is not enabled for archive operations.", formats::label(input)));
    }
    let operation = opts.operation.as_deref().unwrap_or("convert");
    if operation == "extract" && output == "extract" {
        let mut r = result(true, input, output, "archive", "rust", "Entries are extracted on-device by Henka's Rust archive engine with strict path-traversal, symlink, and expansion guards.");
        r.output_label = "Extract files".into();
        r.output_extension = String::new();
        r.limitations = archive_notes(input);
        r.limitations.push("Unsafe entry paths (absolute, drive-prefixed, or containing '..') and symbolic links are skipped and reported.".into());
        r.limitations.push("Extraction is limited to 20,000 entries, 2 GiB total output, and 1 GiB per file; archives exceeding these limits stop with an error.".into());
        return r;
    }
    if operation != "convert" {
        return unsupported(input, output, "archive", format!("Unknown archive operation '{operation}'."));
    }
    if !matches!(output, "zip" | "tar" | "tgz") {
        return unsupported(
            input,
            output,
            "archive",
            format!("{} → {} is not an archive conversion offered by Henka. Supported outputs: ZIP, TAR, TAR.GZ, or extract.", formats::label(input), formats::output_label(output)),
        );
    }
    let mut r = result(true, input, output, "archive", "rust", "Entries are repackaged on-device by Henka's Rust archive engine.");
    r.limitations = archive_notes(input);
    r.limitations.push("Archives are repackaged entry-by-entry; entry order is preserved and compression is re-applied for the target format.".into());
    r.limitations.push("Unsafe entry paths reject the conversion with an explanation instead of writing an unsafe archive.".into());
    if input == "7z" {
        r.limitations.push("Only 7z compression methods supported by sevenz-rust2 (LZMA, LZMA2, BZip2, PPMd, Deflate, Copy, BCJ/Delta filters) can be read; Zstandard/LZ4-filtered 7z files may fail.".into());
    }
    if output == "tgz" {
        r.limitations.push("TAR.GZ uses gzip deflate compression.".into());
    }
    r
}

fn archive_notes(input: &str) -> Vec<String> {
    let mut notes = Vec::new();
    match input {
        "gz" => notes.push("GZ is a single compressed stream; the contained file name is derived from the archive name.".into()),
        "7z" => notes.push("7z archives are read with the pure-Rust sevenz-rust2 decoder.".into()),
        _ => {}
    }
    notes.push("Password-protected archives require the password to be supplied at conversion time; passwords are never stored or logged.".into());
    notes
}

/// Decide whether a pair is supported, which engine executes it, and what the user should know.
pub fn plan(input: &str, output: &str, opts: &PlanOptions) -> PlanResult {
    let input = formats::normalize_id(input);
    let output = if output == "extract" {
        "extract".to_string()
    } else {
        formats::normalize_id(output)
    };
    let input = input.as_str();
    let output = output.as_str();
    if formats::spec(input).is_none() {
        return unsupported(input, output, "unsupported", format!("Unknown input format '{input}'."));
    }
    if output != "extract" && formats::spec(output).is_none() {
        return unsupported(input, output, "unsupported", format!("Unknown output format '{output}'."));
    }
    match formats::category(input) {
        "image" => plan_image(input, output, opts),
        "document" => plan_document(input, output),
        "audio" => plan_audio(input, output),
        "video" => plan_video(input, output),
        "archive" => plan_archive(input, output, opts),
        _ => unsupported(input, output, "unsupported", format!("{} files cannot be converted by Henka.", formats::label(input))),
    }
}

/// Enumerate every conversion target offered for a detected input. Used by the UI so that it
/// never advertises a pair the engine rejects.
pub fn available_targets(input: &str, opts: &PlanOptions) -> Vec<PlanTarget> {
    let input = formats::normalize_id(input);
    let candidates: &[&str] = match formats::category(&input) {
        "image" => &["jpg", "png", "webp", "bmp", "gif", "tiff", "ico", "pdf"],
        "document" => &["pdf", "html", "txt", "csv", "xlsx"],
        "audio" => AUDIO_OUTPUTS,
        "video" => &["mp4", "webm", "mkv", "mp3", "m4a", "wav", "flac", "opus", "ogg"],
        "archive" => ARCHIVE_OUTPUTS,
        _ => &[],
    };
    let mut out = Vec::new();
    for target in candidates {
        let p = plan(&input, target, opts);
        if p.supported {
            out.push(PlanTarget {
                output_format: p.output_format,
                output_label: p.output_label,
                output_extension: p.output_extension,
                engine: p.engine,
                reason: p.reason,
                limitations: p.limitations,
            });
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn image_pairs() {
        let opts = PlanOptions::default();
        assert!(plan("jpg", "png", &opts).supported);
        assert_eq!(plan("png", "webp", &opts).engine, "media");
        let lossless = PlanOptions { lossless: true, ..Default::default() };
        assert_eq!(plan("png", "webp", &lossless).engine, "rust");
        assert!(plan("heic", "jpg", &opts).supported);
        assert_eq!(plan("heic", "jpg", &opts).engine, "platform");
        assert!(!plan("png", "mp3", &opts).supported);
        // AVIF decode is unavailable with the pure-Rust image features selected, so the
        // encoder path cannot be validated and AVIF must not be advertised or planned.
        assert!(!plan("avif", "png", &opts).supported);
        assert!(!plan("png", "avif", &opts).supported);
        assert!(available_targets("avif", &opts).is_empty());
        assert!(!available_targets("png", &opts).iter().any(|t| t.output_format == "avif"));
        // Still images can now be placed on a PDF page; animated images are refused.
        let pdf = plan("png", "pdf", &opts);
        assert!(pdf.supported);
        assert_eq!(pdf.engine, "rust");
        assert!(available_targets("png", &opts).iter().any(|t| t.output_format == "pdf"));
        assert!(!plan("gif", "pdf", &PlanOptions { animated: true, ..Default::default() }).supported);
        assert!(!plan("heic", "pdf", &opts).supported);
    }

    #[test]
    fn animated_blocked_from_still_outputs() {
        let opts = PlanOptions { animated: true, ..Default::default() };
        assert!(!plan("gif", "jpg", &opts).supported);
        assert!(!plan("gif", "png", &opts).supported);
        assert!(plan("gif", "gif", &opts).supported);
        assert!(plan("gif", "webp", &opts).supported);
        assert_eq!(plan("gif", "webp", &opts).engine, "media");
        assert!(!plan("webp", "webm", &opts).supported);
    }

    #[test]
    fn document_pairs_are_honest() {
        let opts = PlanOptions::default();
        assert_eq!(plan("md", "pdf", &opts).engine, "webview");
        assert_eq!(plan("md", "html", &opts).engine, "rust");
        assert_eq!(plan("xlsx", "csv", &opts).engine, "rust");
        assert_eq!(plan("csv", "xlsx", &opts).engine, "rust");
        assert!(!plan("docx", "pdf", &opts).supported);
        assert!(!plan("pptx", "pdf", &opts).supported);
        assert!(!plan("pdf", "txt", &opts).supported);
        assert!(!plan("txt", "docx", &opts).supported);
    }

    #[test]
    fn media_pairs() {
        let opts = PlanOptions::default();
        assert_eq!(plan("mp3", "wav", &opts).engine, "media");
        assert!(plan("mp4", "mp3", &opts).supported);
        assert!(plan("mp4", "mp4", &opts).supported);
        assert!(!plan("wma", "aiff", &opts).supported);
        assert!(!plan("mp3", "mp4", &opts).supported);
    }

    #[test]
    fn archive_pairs() {
        let opts = PlanOptions::default();
        assert!(plan("zip", "7z", &opts).supported == false);
        assert!(plan("zip", "tar", &opts).supported);
        let extract = PlanOptions { operation: Some("extract".into()), ..Default::default() };
        assert!(plan("7z", "extract", &extract).supported);
        assert!(plan("zip", "extract", &opts).supported == false);
        assert!(!plan("zip", "extract", &opts).supported);
    }

    #[test]
    fn targets_never_include_unverified() {
        let opts = PlanOptions::default();
        let docx = available_targets("docx", &opts);
        assert!(docx.is_empty());
        let md: Vec<_> = available_targets("md", &opts).into_iter().map(|t| t.output_format).collect();
        assert!(md.contains(&"pdf".to_string()));
        assert!(md.contains(&"html".to_string()));
        assert!(!md.contains(&"docx".to_string()));
    }
}
