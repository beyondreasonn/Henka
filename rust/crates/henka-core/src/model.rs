use crate::error::CoreError;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DetectedFile {
    pub format: String,
    pub label: String,
    pub category: String,
    pub mime: String,
    pub confidence: String,
    pub size_bytes: u64,
    pub supported: bool,
    pub animated: bool,
    pub pages: u32,
    pub warnings: Vec<String>,
    pub limitations: Vec<String>,
}

impl DetectedFile {
    pub fn unsupported(size_bytes: u64, warnings: Vec<String>) -> Self {
        Self {
            format: "unknown".into(),
            label: "Unknown".into(),
            category: "unsupported".into(),
            mime: "application/octet-stream".into(),
            confidence: "low".into(),
            size_bytes,
            supported: false,
            animated: false,
            pages: 1,
            warnings,
            limitations: vec!["Henka could not identify this file's format from its contents.".into()],
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase", default)]
pub struct Settings {
    /// Image/audio quality where the encoder accepts one (1-100).
    pub quality: Option<u8>,
    /// WebP lossless output.
    pub lossless: Option<bool>,
    /// Bounding box for image resizing; images are never upscaled.
    pub max_width: Option<u32>,
    pub max_height: Option<u32>,
    /// Opaque background (#RRGGBB) used when transparency must be flattened.
    pub background: Option<String>,
    /// Keep EXIF metadata in JPEG output (GPS is always stripped).
    pub keep_metadata: Option<bool>,
    /// Lossy audio/video bitrate.
    pub bitrate_kbps: Option<u32>,
    pub sample_rate: Option<u32>,
    pub channels: Option<u8>,
    /// "h264" (hardware H.264) or "mpeg4" (software fallback).
    pub video_codec: Option<String>,
    /// "aac" or "opus".
    pub audio_codec: Option<String>,
    /// Explicit output bounding box for video.
    pub width: Option<u32>,
    pub height: Option<u32>,
    /// Output frames per second; 0/None keeps source timing.
    pub fps: Option<u32>,
    /// Archive deflate level (0-9).
    pub compression_level: Option<u8>,
    /// Archive password (never persisted or logged).
    pub password: Option<String>,
    /// Page size for WebView print: "a4", "letter", or "source".
    pub page_size: Option<String>,
    /// "portrait", "landscape", or "auto".
    pub orientation: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConvertRequest {
    pub job_id: String,
    pub input_path: String,
    pub output_path: String,
    pub input_format: String,
    pub output_format: String,
    #[serde(default)]
    pub settings: Settings,
    #[serde(default)]
    pub display_name: String,
    /// Archive operation: "convert" (default) or "extract".
    #[serde(default)]
    pub operation: Option<String>,
    /// True when the input was identified as animated by the detector.
    #[serde(default)]
    pub animated: bool,
    /// Page count reported by the detector (used to block multi-page TIFF).
    #[serde(default = "default_pages")]
    pub pages: u32,
}

fn default_pages() -> u32 {
    1
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ConvertOutcome {
    pub success: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub error: Option<CoreError>,
    pub output_path: String,
    pub output_format: String,
    pub output_bytes: u64,
    pub warnings: Vec<String>,
    pub validation: String,
    /// Free-form engine metadata (dimensions, entry counts, sheet name, ...).
    pub metadata: serde_json::Value,
}

impl ConvertOutcome {
    pub fn failure(request: &ConvertRequest, error: CoreError) -> Self {
        Self {
            success: false,
            error: Some(error),
            output_path: request.output_path.clone(),
            output_format: request.output_format.clone(),
            output_bytes: 0,
            warnings: Vec::new(),
            validation: String::new(),
            metadata: serde_json::Value::Null,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanResult {
    pub supported: bool,
    pub input_format: String,
    pub output_format: String,
    pub output_label: String,
    pub output_extension: String,
    pub category: String,
    /// "rust", "webview", "media", or "none".
    pub engine: String,
    pub reason: String,
    pub limitations: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanTarget {
    pub output_format: String,
    pub output_label: String,
    pub output_extension: String,
    pub engine: String,
    pub reason: String,
    pub limitations: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArchiveEntryInfo {
    pub path: String,
    pub size_bytes: u64,
    pub compressed_bytes: Option<u64>,
    pub is_dir: bool,
    pub encrypted: bool,
    /// True when the entry's path would be rejected during extraction.
    pub unsafe_path: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ArchiveListing {
    pub format: String,
    pub entry_count: usize,
    pub total_uncompressed_bytes: u64,
    pub entries: Vec<ArchiveEntryInfo>,
    pub truncated: bool,
    pub warnings: Vec<String>,
}
