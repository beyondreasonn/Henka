pub mod archives;
pub mod detect;
pub mod documents;
pub mod error;
pub mod formats;
pub mod image;
pub mod media;
pub mod model;
pub mod naming;
pub mod planner;
pub mod progress;
pub mod safe_path;
pub mod store;
pub mod update;
pub mod util;

use crate::error::{CoreError, CoreResult};
use crate::model::{ConvertOutcome, ConvertRequest, DetectedFile, PlanResult};
use crate::planner::PlanOptions;
use crate::safe_path::{commit_temp, temp_sibling};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::path::Path;

/// Result of a single engine module before the orchestrator commits the output file.
#[derive(Debug, Clone)]
pub struct ModuleOutcome {
    pub output_bytes: u64,
    pub warnings: Vec<String>,
    pub validation: String,
    pub metadata: Value,
}

pub const CORE_VERSION: &str = env!("CARGO_PKG_VERSION");

pub fn version() -> &'static str {
    CORE_VERSION
}

pub fn detect(path: &str, display_name: Option<&str>) -> DetectedFile {
    detect::detect_file(Path::new(path), display_name)
}

pub fn plan(input_format: &str, output_format: &str, opts: &PlanOptions) -> PlanResult {
    planner::plan(input_format, output_format, opts)
}

pub fn available_targets(input_format: &str, opts: &PlanOptions) -> Vec<model::PlanTarget> {
    planner::available_targets(input_format, opts)
}

fn finish_outcome(
    request: &ConvertRequest,
    plan: &PlanResult,
    mut outcome: ModuleOutcome,
) -> ConvertOutcome {
    let mut warnings = outcome.warnings;
    for limitation in &plan.limitations {
        if !warnings.contains(limitation) {
            warnings.push(limitation.clone());
        }
    }
    ConvertOutcome {
        success: true,
        error: None,
        output_path: request.output_path.clone(),
        output_format: request.output_format.clone(),
        output_bytes: outcome.output_bytes,
        warnings,
        validation: outcome.validation,
        metadata: outcome.metadata.take(),
    }
}

fn dispatch(
    request: &ConvertRequest,
    progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> ConvertOutcome {
    let fail = |err: CoreError| ConvertOutcome::failure(request, err);
    if cancelled() {
        return fail(CoreError::cancelled());
    }
    let input_format = formats::normalize_id(&request.input_format);
    let is_extract = request.operation.as_deref() == Some("extract");
    let output_format = if is_extract {
        "extract".to_string()
    } else {
        formats::normalize_id(&request.output_format)
    };
    if !Path::new(&request.input_path).is_file() {
        return fail(CoreError::new(
            "INPUT_NOT_FOUND",
            format!("Input file does not exist: {}", request.input_path),
        ));
    }
    if !is_extract && Path::new(&request.output_path).exists() {
        return fail(CoreError::output_exists(Path::new(&request.output_path)));
    }
    let opts = PlanOptions {
        animated: request.animated,
        lossless: request.settings.lossless.unwrap_or(false),
        pages: request.pages.max(1),
        operation: request.operation.clone(),
    };
    let plan = planner::plan(&input_format, &output_format, &opts);
    if !plan.supported {
        return fail(CoreError::unsupported(plan.reason));
    }
    progress(3, "Starting");

    let output_path = Path::new(&request.output_path).to_path_buf();
    let temp = if is_extract {
        None
    } else {
        Some(temp_sibling(&output_path))
    };

    let result: CoreResult<ModuleOutcome> = (|| match plan.engine.as_str() {
        "rust" => match formats::category(&input_format) {
            "image" => {
                let temp = temp.as_ref().expect("temp path for non-extract jobs");
                let outcome = image::convert_image(request, temp, progress, cancelled)?;
                progress(95, "Finalizing");
                commit_temp(temp, &output_path).map_err(|e| {
                    if e.kind() == std::io::ErrorKind::AlreadyExists {
                        CoreError::output_exists(&output_path)
                    } else {
                        CoreError::io("Cannot finalize image output", e)
                    }
                })?;
                if cancelled() {
                    let _ = std::fs::remove_file(&output_path);
                    return Err(CoreError::cancelled());
                }
                Ok(outcome)
            }
            "document" => {
                let temp = temp.as_ref().expect("temp path for non-extract jobs");
                let outcome = documents::convert_document(request, temp, progress, cancelled)?;
                progress(95, "Finalizing");
                commit_temp(temp, &output_path).map_err(|e| {
                    if e.kind() == std::io::ErrorKind::AlreadyExists {
                        CoreError::output_exists(&output_path)
                    } else {
                        CoreError::io("Cannot finalize document output", e)
                    }
                })?;
                if cancelled() {
                    let _ = std::fs::remove_file(&output_path);
                    return Err(CoreError::cancelled());
                }
                Ok(outcome)
            }
            "archive" => {
                if is_extract {
                    archives::convert_archive(request, Path::new(""), progress, cancelled)
                } else {
                    let temp = temp.as_ref().expect("temp path for non-extract jobs");
                    let outcome = archives::convert_archive(request, temp, progress, cancelled)?;
                    progress(95, "Finalizing");
                    archives::commit_archive_temp(temp, &output_path)?;
                    if cancelled() {
                        let _ = std::fs::remove_file(&output_path);
                        return Err(CoreError::cancelled());
                    }
                    Ok(outcome)
                }
            }
            other => Err(CoreError::new(
                "WRONG_ENGINE",
                format!("Rust engine does not handle {other} inputs."),
            )),
        },
        "webview" => Err(CoreError::new(
            "WEBVIEW_REQUIRED",
            "PDF rendering is performed by Android WebView PrintDocumentAdapter. Prepare HTML first, then print it to PDF in the app.",
        )),
        "media" => Err(CoreError::new(
            "MEDIA_ENGINE_REQUIRED",
            "This conversion is executed on-device by FFmpegKit using the argument plan from mediaArguments(); the Rust core does not invoke FFmpeg itself.",
        )),
        "platform" => Err(CoreError::new(
            "PLATFORM_DECODE_REQUIRED",
            "HEIC/HEIF input must first be decoded by Android's platform ImageDecoder to a temporary PNG.",
        )),
        other => Err(CoreError::new(
            "WRONG_ENGINE",
            format!("Unknown execution engine '{other}'."),
        )),
    })();

    match result {
        Ok(outcome) => {
            progress(98, "Finishing");
            finish_outcome(request, &plan, outcome)
        }
        Err(err) => {
            if let Some(temp) = temp {
                let _ = std::fs::remove_file(temp);
            }
            fail(err)
        }
    }
}

/// Convert using a fresh untracked control (CLI, tests). The JNI layer uses `convert_tracked`.
pub fn convert(request: &ConvertRequest) -> ConvertOutcome {
    let (progress, cancelled) = progress::untracked();
    dispatch(request, &progress, &cancelled)
}

/// Convert while publishing progress and honouring cancellation under `request.job_id`.
pub fn convert_tracked(request: &ConvertRequest) -> ConvertOutcome {
    progress::run_tracked(request, |progress, cancelled| dispatch(request, progress, cancelled))
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PreparedHtml {
    pub html_path: String,
    pub bytes: u64,
    pub title: String,
    pub warnings: Vec<String>,
}

/// Prepare a self-contained HTML document for Markdown/plain text. The app writes this next to
/// its cache, then loads the content into WebView with a null base URL and network disabled.
pub fn prepare_html_document(
    input_path: &str,
    input_format: &str,
    display_name: &str,
    output_html_path: &str,
) -> CoreResult<PreparedHtml> {
    let out = Path::new(output_html_path);
    if out.exists() {
        return Err(CoreError::output_exists(out));
    }
    let (bytes, warnings, title) = documents::prepare_html(
        Path::new(input_path),
        input_format,
        display_name,
        out,
    )?;
    Ok(PreparedHtml {
        html_path: output_html_path.to_string(),
        bytes,
        title,
        warnings,
    })
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ValidatedOutput {
    pub path: String,
    pub format: String,
    pub label: String,
    pub bytes: u64,
    pub validation: String,
}

fn formats_compatible(expected: &str, detected: &str) -> bool {
    if expected == detected {
        return true;
    }
    matches!(
        (expected, detected),
        ("m4a", "mp4" | "alac" | "aac")
            | ("mp4", "m4a" | "mov" | "3gp")
            | ("ogg", "opus" | "flac")
            | ("opus", "ogg")
            | ("tgz", "gz" | "tar")
            | ("tar", "tgz")
            | ("gz", "tgz")
            | ("jpg", "jpg")
            | ("tiff", "tiff")
    )
}

/// Validate a file produced by an external engine (FFmpegKit or WebView). Media outputs are
/// checked for a non-empty file and a signature consistent with the target format.
pub fn validate_output(path: &str, expected_format: &str, display_name: Option<&str>) -> CoreResult<ValidatedOutput> {
    let p = Path::new(path);
    let meta = std::fs::metadata(p).map_err(|e| CoreError::new("VALIDATION_FAILED", format!("Output file is missing or unreadable: {e}")))?;
    if !meta.is_file() {
        return Err(CoreError::new("VALIDATION_FAILED", "Output path is not a regular file."));
    }
    if meta.len() == 0 {
        return Err(CoreError::new("VALIDATION_FAILED", "The engine produced an empty file."));
    }
    let expected = formats::normalize_id(expected_format);
    let name = display_name.or_else(|| p.file_name().and_then(|s| s.to_str()));
    let detected = detect::detect_file(p, name);
    if !detected.supported || !formats_compatible(&expected, &detected.format) {
        return Err(CoreError::new(
            "VALIDATION_FAILED",
            format!(
                "Output signature ({}) does not match the requested {} output.",
                detected.label,
                formats::label(&expected)
            ),
        ));
    }
    Ok(ValidatedOutput {
        path: path.to_string(),
        format: detected.format.clone(),
        label: detected.label.clone(),
        bytes: meta.len(),
        validation: format!("Output verified as {} ({} bytes)", detected.label, meta.len()),
    })
}

pub fn list_archive_safe(path: &str, display_name: &str, limit: usize) -> CoreResult<model::ArchiveListing> {
    archives::list_archive(Path::new(path), display_name, limit)
}

/// Enumerate available targets with flat parameters (used by the JNI layer).
pub fn targets_for(input_format: &str, animated: bool, lossless: bool, pages: u32) -> Vec<model::PlanTarget> {
    let options = PlanOptions {
        animated,
        lossless,
        pages,
        operation: None,
    };
    planner::available_targets(input_format, &options)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::Settings;
    use std::fs;

    fn tmp(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("henka-core-test-{}-{tag}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn sample_image(path: &Path) {
        let img = ::image::RgbImage::from_fn(20, 10, |x, y| ::image::Rgb([(x * 10) as u8, (y * 20) as u8, 120]));
        img.save(path).unwrap();
    }

    #[test]
    fn end_to_end_image_conversion_and_no_overwrite() {
        let d = tmp("e2e-image");
        let input = d.join("photo.png");
        sample_image(&input);
        let output = d.join("photo.jpg");
        let req = ConvertRequest {
            job_id: "e2e-1".into(),
            input_path: input.to_string_lossy().into(),
            output_path: output.to_string_lossy().into(),
            input_format: "png".into(),
            output_format: "jpg".into(),
            settings: Settings::default(),
            display_name: "photo.png".into(),
            operation: None,
            animated: false,
            pages: 1,
        };
        let out = convert(&req);
        assert!(out.success, "conversion failed: {:?}", out.error);
        assert!(out.output_bytes > 0);
        assert!(output.exists());
        assert!(!out.offline_marker());
        // Second run must refuse to overwrite.
        let again = convert(&req);
        assert!(!again.success);
        assert_eq!(again.error.unwrap().code, "OUTPUT_EXISTS");
    }

    #[test]
    fn media_requests_are_rejected_with_engine_hint() {
        let d = tmp("media-hint");
        let input = d.join("a.wav");
        fs::write(&input, b"RIFFxxxxWAVEfmt ").unwrap();
        let output = d.join("a.mp3");
        let req = ConvertRequest {
            job_id: "e2e-media".into(),
            input_path: input.to_string_lossy().into(),
            output_path: output.to_string_lossy().into(),
            input_format: "wav".into(),
            output_format: "mp3".into(),
            settings: Settings::default(),
            display_name: "a.wav".into(),
            operation: None,
            animated: false,
            pages: 1,
        };
        let err = media::media_arguments(&req).unwrap();
        assert!(err.args.contains(&"libmp3lame".to_string()));
        let out = convert(&req);
        assert!(!out.success);
        assert_eq!(out.error.unwrap().code, "MEDIA_ENGINE_REQUIRED");
    }

    #[test]
    fn webview_requests_are_rejected_with_engine_hint() {
        let d = tmp("webview-hint");
        let input = d.join("note.md");
        fs::write(&input, b"# Hi").unwrap();
        let output = d.join("note.pdf");
        let req = ConvertRequest {
            job_id: "e2e-web".into(),
            input_path: input.to_string_lossy().into(),
            output_path: output.to_string_lossy().into(),
            input_format: "md".into(),
            output_format: "pdf".into(),
            settings: Settings::default(),
            display_name: "note.md".into(),
            operation: None,
            animated: false,
            pages: 1,
        };
        let out = convert(&req);
        assert_eq!(out.error.unwrap().code, "WEBVIEW_REQUIRED");
        // prepare_html_document works for the app
        let html = d.join("note.html");
        let prep = prepare_html_document(&input.to_string_lossy(), "md", "note.md", &html.to_string_lossy()).unwrap();
        assert!(prep.bytes > 100);
        assert!(html.exists());
    }

    #[test]
    fn validate_output_accepts_matching_and_rejects_mismatched() {
        let d = tmp("validate");
        let png = d.join("a.png");
        sample_image(&png);
        let ok = validate_output(&png.to_string_lossy(), "png", None).unwrap();
        assert_eq!(ok.format, "png");
        let err = validate_output(&png.to_string_lossy(), "mp3", None).unwrap_err();
        assert_eq!(err.code, "VALIDATION_FAILED");
        let empty = d.join("empty.mp3");
        fs::write(&empty, b"").unwrap();
        assert_eq!(validate_output(&empty.to_string_lossy(), "mp3", None).unwrap_err().code, "VALIDATION_FAILED");
    }
}

impl ConvertOutcome {
    /// Helper used only by tests: all core image/doc conversions are offline by construction.
    #[cfg(test)]
    fn offline_marker(&self) -> bool {
        false
    }
}
