//! C ABI (Dart FFI) facade over `henka-core`.
//!
//! The Flutter UI talks to Rust through two C functions:
//!
//! * `henka_ffi_call(method, request_json)` returns a newly allocated JSON envelope.
//! * `henka_ffi_free(ptr)` releases a string returned by `henka_ffi_call`.
//!
//! Every envelope is either `{"ok":true,"data": ...}` or
//! `{"ok":false,"error":{"code":"...","message":"..."}}`. No Rust panic is allowed to
//! unwind across the FFI boundary. The same shared library still exports the JNI
//! symbols used by the Kotlin platform-engine helper.
//!
//! Request/response payloads reuse the camelCase JSON shapes of `henka-core`.

use henka_core::error::CoreError;
use henka_core::model::{ConvertRequest, DetectedFile, PlanResult};
use henka_core::planner::{self, PlanOptions};
use henka_core::progress;
use henka_core::{naming, store, update};
use serde::Deserialize;
use serde_json::{json, Value};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", default)]
struct PlanRequest {
    input_format: String,
    output_format: String,
    animated: bool,
    lossless: bool,
    pages: u32,
    operation: Option<String>,
}

impl Default for PlanRequest {
    fn default() -> Self {
        Self {
            input_format: String::new(),
            output_format: String::new(),
            animated: false,
            lossless: false,
            pages: 1,
            operation: None,
        }
    }
}

fn ok(data: Value) -> Value {
    json!({ "ok": true, "data": data })
}

fn fail(code: &str, message: impl Into<String>) -> Value {
    json!({
        "ok": false,
        "error": { "code": code, "message": message.into() }
    })
}

fn core_fail(err: CoreError) -> Value {
    fail(&err.code, err.message)
}

fn field<'a>(value: &'a Value, key: &str) -> Option<&'a str> {
    value.get(key).and_then(Value::as_str)
}

fn required<'a>(value: &'a Value, key: &str) -> Result<&'a str, Value> {
    field(value, key)
        .filter(|s| !s.is_empty())
        .ok_or_else(|| fail("INVALID_REQUEST", format!("Missing required string field '{key}'.")))
}

fn flag(value: &Value, key: &str, default: bool) -> bool {
    value.get(key).and_then(Value::as_bool).unwrap_or(default)
}

fn positive_u32(value: &Value, key: &str, default: u32) -> u32 {
    value
        .get(key)
        .and_then(Value::as_u64)
        .map(|v| v.min(u32::MAX as u64) as u32)
        .filter(|v| *v > 0)
        .unwrap_or(default)
}

fn parse_request(raw: &str) -> Result<ConvertRequest, CoreError> {
    serde_json::from_str::<ConvertRequest>(raw)
        .map_err(|e| CoreError::invalid_input(format!("Invalid conversion request: {e}")))
}

/// Core dispatcher shared by the C ABI and unit tests. Never panics for bad input.
pub fn dispatch(method: &str, request_json: &str) -> Value {
    let parsed: Result<Value, _> = if request_json.trim().is_empty() {
        Ok(json!({}))
    } else {
        serde_json::from_str::<Value>(request_json)
    };
    let req = match parsed {
        Ok(v) if v.is_object() => v,
        Ok(_) => return fail("INVALID_REQUEST", "Request must be a JSON object."),
        Err(e) => return fail("INVALID_REQUEST", format!("Invalid request JSON: {e}")),
    };

    match method {
        "version" => ok(json!({
            "version": env!("CARGO_PKG_VERSION"),
            "core": format!("henka-core/{}", henka_core::version()),
            "abi": 1
        })),
        "detect" => match required(&req, "path") {
            Ok(path) => {
                let name = field(&req, "displayName").filter(|s| !s.is_empty());
                let detected: DetectedFile = henka_core::detect(path, name);
                ok(serde_json::to_value(detected).unwrap_or_else(|_| json!({})))
            }
            Err(e) => e,
        },
        "targets" => match required(&req, "inputFormat") {
            Ok(input) => {
                let targets = henka_core::targets_for(
                    input,
                    flag(&req, "animated", false),
                    flag(&req, "lossless", false),
                    positive_u32(&req, "pages", 1),
                );
                ok(json!({ "targets": targets }))
            }
            Err(e) => e,
        },
        "plan" => match serde_json::from_value::<PlanRequest>(req.clone()) {
            Ok(plan_req) => {
                let opts = PlanOptions {
                    animated: plan_req.animated,
                    lossless: plan_req.lossless,
                    pages: plan_req.pages.max(1),
                    operation: plan_req.operation,
                };
                let plan: PlanResult =
                    planner::plan(&plan_req.input_format, &plan_req.output_format, &opts);
                ok(serde_json::to_value(plan).unwrap_or_else(|_| json!({})))
            }
            Err(e) => fail("INVALID_REQUEST", format!("Invalid plan request: {e}")),
        },
        "convert" => match parse_request(request_json) {
            Ok(request) => {
                let outcome = henka_core::convert_tracked(&request);
                ok(serde_json::to_value(outcome).unwrap_or_else(|_| {
                    json!({
                        "success": false,
                        "error": { "code": "SERIALIZATION_ERROR", "message": "Could not serialize conversion outcome." },
                        "outputPath": "",
                        "outputFormat": "",
                        "outputBytes": 0,
                        "warnings": [],
                        "validation": "",
                        "metadata": null
                    })
                }))
            }
            Err(err) => core_fail(err),
        },
        "validate" => {
            let (path, expected) = match (required(&req, "path"), required(&req, "expectedFormat")) {
                (Ok(p), Ok(f)) => (p, f),
                (Err(e), _) | (_, Err(e)) => return e,
            };
            let name = field(&req, "displayName").filter(|s| !s.is_empty());
            match henka_core::validate_output(path, expected, name) {
                Ok(validated) => ok(json!({
                    "format": validated.format,
                    "label": validated.label,
                    "bytes": validated.bytes,
                    "validation": validated.validation
                })),
                Err(err) => core_fail(err),
            }
        }
        "mediaArguments" => match parse_request(request_json) {
            Ok(request) => match henka_core::media::media_arguments(&request) {
                Ok(args) => ok(json!({ "args": args.args, "warnings": args.warnings })),
                Err(err) => core_fail(err),
            },
            Err(err) => core_fail(err),
        },
        "prepareHtml" => {
            let input = match required(&req, "inputPath") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let format = match required(&req, "inputFormat") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let output = match required(&req, "outputHtmlPath") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let name = field(&req, "displayName").unwrap_or("document");
            match henka_core::prepare_html_document(input, format, name, output) {
                Ok(prepared) => ok(json!({
                    "htmlPath": prepared.html_path,
                    "bytes": prepared.bytes,
                    "title": prepared.title,
                    "warnings": prepared.warnings
                })),
                Err(err) => core_fail(err),
            }
        }
        "listArchive" => {
            let path = match required(&req, "path") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let name = field(&req, "displayName").unwrap_or("archive");
            let limit = positive_u32(&req, "limit", 200) as usize;
            match henka_core::list_archive_safe(path, name, limit) {
                Ok(listing) => ok(serde_json::to_value(listing).unwrap_or_else(|_| json!({}))),
                Err(err) => core_fail(err),
            }
        }
        "evaluateReleases" => {
            let current = match required(&req, "currentVersion") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let result = match req.get("releases") {
                Some(Value::Array(list)) => update::evaluate_releases(current, list),
                Some(Value::String(text)) => update::evaluate_releases_json(current, text),
                _ => return fail("INVALID_REQUEST", "Field 'releases' must be a JSON array or string."),
            };
            match result {
                Ok(decision) => ok(serde_json::to_value(decision).unwrap_or_else(|_| json!({}))),
                Err(err) => core_fail(err),
            }
        }
        "suggestOutputName" => {
            let input = match required(&req, "inputName") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let format = match required(&req, "outputFormat") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let extension = field(&req, "extension").unwrap_or("");
            ok(json!({
                "name": naming::suggested_output_name(input, format, extension)
            }))
        }
        "sanitizeFileName" => {
            let name = match required(&req, "name") {
                Ok(v) => v,
                Err(e) => return e,
            };
            let fallback = field(&req, "fallback").filter(|s| !s.is_empty()).unwrap_or("file");
            ok(json!({ "name": naming::sanitize_file_name(name, fallback) }))
        }
        "baseName" => {
            let name = match required(&req, "name") {
                Ok(v) => v,
                Err(e) => return e,
            };
            ok(json!({ "baseName": naming::base_name(name) }))
        }
        "writeStore" => {
            let (dir, name, text) = match (
                required(&req, "dir"),
                required(&req, "name"),
                required(&req, "json"),
            ) {
                (Ok(d), Ok(n), Ok(t)) => (d, n, t),
                (Err(e), _, _) | (_, Err(e), _) | (_, _, Err(e)) => return e,
            };
            match store::write_store(dir, name, text) {
                Ok(()) => ok(json!({ "written": true })),
                Err(err) => core_fail(err),
            }
        }
        "readStore" => {
            let (dir, name) = match (required(&req, "dir"), required(&req, "name")) {
                (Ok(d), Ok(n)) => (d, n),
                (Err(e), _) | (_, Err(e)) => return e,
            };
            let max = req.get("maxBytes").and_then(Value::as_u64);
            match store::read_store(dir, name, max) {
                Ok(Some(text)) => ok(json!({ "found": true, "text": text })),
                Ok(None) => ok(json!({ "found": false, "text": "" })),
                Err(err) => core_fail(err),
            }
        }
        "removeCachePath" => {
            let (root, path) = match (required(&req, "root"), required(&req, "path")) {
                (Ok(r), Ok(p)) => (r, p),
                (Err(e), _) | (_, Err(e)) => return e,
            };
            match store::remove_within(root, path) {
                Ok(removed) => ok(json!({ "removed": removed })),
                Err(err) => core_fail(err),
            }
        }
        "dirSize" => {
            let path = match required(&req, "path") {
                Ok(p) => p,
                Err(e) => return e,
            };
            match store::dir_size(path) {
                Ok(bytes) => ok(json!({ "bytes": bytes })),
                Err(err) => core_fail(err),
            }
        }
        "cancel" => {
            if let Some(job_id) = field(&req, "jobId").filter(|s| !s.is_empty()) {
                progress::cancel(job_id);
            }
            ok(json!({ "cancelled": true }))
        }
        "progress" => {
            let job_id = field(&req, "jobId").unwrap_or("");
            match progress::snapshot(job_id) {
                Some(snap) => ok(serde_json::to_value(snap).unwrap_or_else(|_| json!({}))),
                None => ok(json!({
                    "jobId": job_id,
                    "percent": 0,
                    "stage": "Queued",
                    "active": false,
                    "cancelled": false
                })),
            }
        }
        other => fail("UNKNOWN_METHOD", format!("Unknown FFI method: {other}")),
    }
}

unsafe fn c_string_to_owned(ptr: *const c_char) -> Result<String, Value> {
    if ptr.is_null() {
        return Err(fail("INVALID_REQUEST", "Null string pointer passed to native engine."));
    }
    CStr::from_ptr(ptr)
        .to_str()
        .map(|s| s.to_owned())
        .map_err(|_| fail("INVALID_REQUEST", "Request was not valid UTF-8."))
}

fn into_c_string(value: Value) -> *mut c_char {
    let text = value.to_string();
    // JSON never contains interior NUL bytes because serde_json escapes control characters.
    CString::new(text)
        .map(CString::into_raw)
        .unwrap_or(std::ptr::null_mut())
}

/// # Safety
/// `method` and `request_json` must be null-terminated UTF-8 C strings, or null.
/// The returned pointer must be released with [`henka_ffi_free`].
#[no_mangle]
pub unsafe extern "C" fn henka_ffi_call(
    method: *const c_char,
    request_json: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(AssertUnwindSafe(|| {
        let method = match c_string_to_owned(method) {
            Ok(m) => m,
            Err(e) => return e,
        };
        // A null JSON pointer is treated as an empty object; malformed UTF-8 is rejected.
        let raw = if request_json.is_null() {
            String::new()
        } else {
            match c_string_to_owned(request_json) {
                Ok(r) => r,
                Err(e) => return e,
            }
        };
        dispatch(&method, &raw)
    }));
    let value = match result {
        Ok(v) => v,
        Err(_) => fail(
            "INTERNAL_PANIC",
            "The Rust engine encountered an unexpected internal error. No input file was modified.",
        ),
    };
    into_c_string(value)
}

/// # Safety
/// `ptr` must be either null or a pointer previously returned by [`henka_ffi_call`] and
/// not yet freed.
#[no_mangle]
pub unsafe extern "C" fn henka_ffi_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        let _ = catch_unwind(AssertUnwindSafe(|| {
            drop(CString::from_raw(ptr));
        }));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_path(name: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        std::env::temp_dir().join(format!("henka-ffi-test-{nanos}-{name}"))
    }

    #[test]
    fn version_envelope() {
        let value = dispatch("version", "{}");
        assert_eq!(value["ok"], true);
        assert_eq!(value["data"]["core"], "henka-core/0.2.0");
    }

    #[test]
    fn assist_methods_work_through_ffi() {
        let naming = dispatch(
            "suggestOutputName",
            r#"{"inputName":"holiday.JPG","outputFormat":"pdf","extension":"pdf"}"#,
        );
        assert_eq!(naming["ok"], true);
        assert_eq!(naming["data"]["name"], "holiday.pdf");

        let sanitized = dispatch("sanitizeFileName", r#"{"name":"../../my photo.png"}"#);
        assert_eq!(sanitized["data"]["name"], "my_photo.png");

        let releases = json!([
            {
                "tag_name": "v0.3.0",
                "draft": false,
                "prerelease": false,
                "html_url": "https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0",
                "body": "Notes",
                "assets": [{
                    "name": "Henka-0.3.0-arm64-release.apk",
                    "browser_download_url": "https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk",
                    "size": 10
                }]
            }
        ]);
        let evaluated = dispatch(
            "evaluateReleases",
            &json!({"currentVersion": "0.2.0", "releases": releases}).to_string(),
        );
        assert_eq!(evaluated["ok"], true, "{evaluated}");
        assert_eq!(evaluated["data"]["updateAvailable"], true);
        assert_eq!(evaluated["data"]["latestVersion"], "0.3.0");

        let store_dir = temp_path("store");
        let dir_text = store_dir.to_string_lossy().to_string();
        let written = dispatch(
            "writeStore",
            &json!({"dir": dir_text, "name": "settings", "json": "{\"themeMode\":\"dark\"}"}).to_string(),
        );
        assert_eq!(written["ok"], true, "{written}");
        let read = dispatch("readStore", &json!({"dir": dir_text, "name": "settings"}).to_string());
        assert_eq!(read["data"]["found"], true);
        assert_eq!(read["data"]["text"], "{\"themeMode\":\"dark\"}");
        let size = dispatch("dirSize", &json!({"path": dir_text}).to_string());
        assert!(size["data"]["bytes"].as_u64().unwrap() > 0);
        let removed = dispatch(
            "removeCachePath",
            &json!({"root": dir_text, "path": format!("{dir_text}/settings.json")}).to_string(),
        );
        assert_eq!(removed["data"]["removed"], true);
        let _ = fs::remove_dir_all(&store_dir);
    }

    #[test]
    fn malformed_requests_never_panic() {
        assert_eq!(dispatch("detect", "{not json")["ok"], false);
        assert_eq!(dispatch("detect", "[]")["ok"], false);
        assert_eq!(dispatch("detect", "{}")["error"]["code"], "INVALID_REQUEST");
        assert_eq!(dispatch("nope", "{}")["error"]["code"], "UNKNOWN_METHOD");
        assert_eq!(dispatch("convert", "{}")["ok"], false);
        assert_eq!(dispatch("convert", "{}")["error"]["code"], "INVALID_INPUT");
    }

    #[test]
    fn plan_and_targets_match_core() {
        let plan = dispatch(
            "plan",
            r#"{"inputFormat":"png","outputFormat":"jpg","animated":false,"lossless":false,"pages":1}"#,
        );
        assert_eq!(plan["ok"], true);
        assert_eq!(plan["data"]["supported"], true);
        assert_eq!(plan["data"]["engine"], "rust");

        let targets = dispatch("targets", r#"{"inputFormat":"png","animated":false}"#);
        let list = targets["data"]["targets"].as_array().unwrap();
        assert!(!list.is_empty());
        assert!(list.iter().any(|t| t["outputFormat"] == "webp"));
    }

    #[test]
    fn unsupported_pair_is_explained() {
        let plan = dispatch(
            "plan",
            r#"{"inputFormat":"pdf","outputFormat":"jpg","animated":false,"lossless":false,"pages":1}"#,
        );
        assert_eq!(plan["ok"], true);
        assert_eq!(plan["data"]["supported"], false);
        assert!(!plan["data"]["reason"].as_str().unwrap().is_empty());
    }

    #[test]
    fn png_to_jpg_through_c_abi() {
        // 2x2 red PNG generated offline.
        let png: [u8; 73] = [
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x02, 0x00, 0x00,
            0x00, 0xFD, 0xD4, 0x9A, 0x73, 0x00, 0x00, 0x00, 0x10, 0x49, 0x44, 0x41, 0x54, 0x78,
            0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x44, 0x0C, 0x10, 0x0A, 0x00, 0x1F, 0xEE, 0x03,
            0xFD, 0x8B, 0x5F, 0x14, 0xD4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ];
        let input = temp_path("in.png");
        let output = temp_path("out.jpg");
        fs::write(&input, png).unwrap();

        let detect = dispatch(
            "detect",
            &json!({ "path": input.to_string_lossy(), "displayName": "sample.png" }).to_string(),
        );
        assert_eq!(detect["data"]["format"], "png");
        assert_eq!(detect["data"]["supported"], true);

        let request = json!({
            "jobId": "ffi-test-job",
            "inputPath": input.to_string_lossy(),
            "outputPath": output.to_string_lossy(),
            "inputFormat": "png",
            "outputFormat": "jpg",
            "settings": { "quality": 90, "background": "#FFFFFF" },
            "displayName": "sample.png",
            "animated": false,
            "pages": 1
        });
        let outcome = dispatch("convert", &request.to_string());
        assert_eq!(outcome["ok"], true, "{outcome}");
        assert_eq!(outcome["data"]["success"], true, "{outcome}");
        assert_eq!(outcome["data"]["outputFormat"], "jpg");

        let validate = dispatch(
            "validate",
            &json!({
                "path": output.to_string_lossy(),
                "expectedFormat": "jpg",
                "displayName": "sample.jpg"
            })
            .to_string(),
        );
        assert_eq!(validate["ok"], true);
        assert_eq!(validate["data"]["format"], "jpg");

        // Raw C ABI round trip and free.
        let method = CString::new("version").unwrap();
        let req = CString::new("{}").unwrap();
        let ptr = unsafe { henka_ffi_call(method.as_ptr(), req.as_ptr()) };
        assert!(!ptr.is_null());
        let text = unsafe { CStr::from_ptr(ptr) }.to_str().unwrap().to_owned();
        assert!(text.contains("\"ok\":true"));
        unsafe { henka_ffi_free(ptr) };
        unsafe { henka_ffi_free(std::ptr::null_mut()) };

        let _ = fs::remove_file(&input);
        let _ = fs::remove_file(&output);
    }
}
