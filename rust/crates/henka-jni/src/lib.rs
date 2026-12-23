pub mod ffi;

use henka_core::error::CoreError;
use henka_core::model::{ConvertRequest, DetectedFile, PlanResult};
use henka_core::planner::{self, PlanOptions};
use henka_core::progress;
use jni::objects::{JClass, JString};
use jni::sys::{jboolean, jint, jstring};
use jni::JNIEnv;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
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

fn read_string(env: &mut JNIEnv, value: &JString) -> String {
    if value.is_null() {
        return String::new();
    }
    env.get_string(value).map(|s| s.into()).unwrap_or_default()
}

fn new_string(env: &mut JNIEnv, value: String) -> jstring {
    match env.new_string(value) {
        Ok(s) => s.into_raw(),
        Err(_) => std::ptr::null_mut(),
    }
}

fn safe_call(env: &mut JNIEnv, work: impl FnOnce(&mut JNIEnv) -> Value) -> jstring {
    let outcome = catch_unwind(AssertUnwindSafe(|| work(&mut *env)));
    let value = match outcome {
        Ok(v) => v,
        Err(_) => json!({
            "success": false,
            "error": { "code": "INTERNAL_PANIC", "message": "The native engine encountered an unexpected internal error. The input file was not modified." }
        }),
    };
    new_string(env, value.to_string())
}

fn error_value(err: CoreError) -> Value {
    json!({ "code": err.code, "message": err.message })
}

fn parse_request(raw: &str) -> Result<ConvertRequest, CoreError> {
    serde_json::from_str::<ConvertRequest>(raw)
        .map_err(|e| CoreError::invalid_input(format!("Invalid conversion request: {e}")))
}

/// JSON envelope for operations with engine-specific result payloads.
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct ListEnvelope {
    success: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    listing: Option<henka_core::model::ArchiveListing>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<CoreError>,
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeVersion(
    mut env: JNIEnv,
    _class: JClass,
) -> jstring {
    let version = format!("henka-core/{}", henka_core::version());
    new_string(&mut env, version)
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeDetectFile(
    mut env: JNIEnv,
    _class: JClass,
    path: JString,
    display_name: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let path = read_string(env, &path);
        let name = read_string(env, &display_name);
        let detected: DetectedFile = henka_core::detect(&path, if name.is_empty() { None } else { Some(&name) });
        serde_json::to_value(detected).unwrap_or_else(|_| json!({}))
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeAvailableTargets(
    mut env: JNIEnv,
    _class: JClass,
    input_format: JString,
    animated: jboolean,
    lossless: jboolean,
    pages: jint,
) -> jstring {
    safe_call(&mut env, |env| {
        let input = read_string(env, &input_format);
        let targets = henka_core::targets_for(&input, animated != 0, lossless != 0, pages.max(1) as u32);
        serde_json::to_value(targets).unwrap_or_else(|_| json!([]))
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativePlan(
    mut env: JNIEnv,
    _class: JClass,
    request_json: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let raw = read_string(env, &request_json);
        let parsed: Result<PlanRequest, _> = serde_json::from_str(&raw);
        match parsed {
            Ok(req) => {
                let opts = PlanOptions {
                    animated: req.animated,
                    lossless: req.lossless,
                    pages: req.pages.max(1),
                    operation: req.operation,
                };
                let plan: PlanResult = planner::plan(&req.input_format, &req.output_format, &opts);
                serde_json::to_value(plan).unwrap_or_else(|_| json!({}))
            }
            Err(e) => json!({
                "supported": false,
                "inputFormat": "",
                "outputFormat": "",
                "outputLabel": "",
                "outputExtension": "",
                "category": "unsupported",
                "engine": "none",
                "reason": format!("Invalid plan request: {e}"),
                "limitations": []
            }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeConvert(
    mut env: JNIEnv,
    _class: JClass,
    request_json: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let raw = read_string(env, &request_json);
        match parse_request(&raw) {
            Ok(request) => {
                let outcome = henka_core::convert_tracked(&request);
                serde_json::to_value(outcome).unwrap_or_else(|_| json!({
                    "success": false,
                    "error": { "code": "SERIALIZATION_ERROR", "message": "Could not serialize conversion outcome." },
                    "outputPath": "",
                    "outputFormat": "",
                    "outputBytes": 0,
                    "warnings": [],
                    "validation": "",
                    "metadata": null
                }))
            }
            Err(err) => json!({
                "success": false,
                "error": error_value(err),
                "outputPath": "",
                "outputFormat": "",
                "outputBytes": 0,
                "warnings": [],
                "validation": "",
                "metadata": null
            }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeCancel(
    _env: JNIEnv,
    _class: JClass,
    job_id: JString,
) {
    // Reading a JString requires an env; use a separate wrapper so a bad argument cannot panic
    // across the FFI boundary.
    let mut env = _env;
    let _ = catch_unwind(AssertUnwindSafe(|| {
        let id = read_string(&mut env, &job_id);
        if !id.is_empty() {
            progress::cancel(&id);
        }
    }));
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeProgress(
    mut env: JNIEnv,
    _class: JClass,
    job_id: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let id = read_string(env, &job_id);
        match progress::snapshot(&id) {
            Some(snap) => serde_json::to_value(snap).unwrap_or_else(|_| json!({})),
            None => json!({
                "jobId": id,
                "percent": 0,
                "stage": "Queued",
                "active": false,
                "cancelled": false
            }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeMediaArguments(
    mut env: JNIEnv,
    _class: JClass,
    request_json: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let raw = read_string(env, &request_json);
        match parse_request(&raw) {
            Ok(request) => match henka_core::media::media_arguments(&request) {
                Ok(args) => json!({ "success": true, "args": args.args, "warnings": args.warnings }),
                Err(err) => json!({ "success": false, "args": [], "warnings": [], "error": error_value(err) }),
            },
            Err(err) => json!({ "success": false, "args": [], "warnings": [], "error": error_value(err) }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativePrepareHtml(
    mut env: JNIEnv,
    _class: JClass,
    input_path: JString,
    input_format: JString,
    display_name: JString,
    output_html_path: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let input = read_string(env, &input_path);
        let format = read_string(env, &input_format);
        let name = read_string(env, &display_name);
        let output = read_string(env, &output_html_path);
        match henka_core::prepare_html_document(&input, &format, &name, &output) {
            Ok(prepared) => json!({
                "success": true,
                "htmlPath": prepared.html_path,
                "bytes": prepared.bytes,
                "title": prepared.title,
                "warnings": prepared.warnings
            }),
            Err(err) => json!({ "success": false, "error": error_value(err), "warnings": [] }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeValidateOutput(
    mut env: JNIEnv,
    _class: JClass,
    path: JString,
    expected_format: JString,
    display_name: JString,
) -> jstring {
    safe_call(&mut env, |env| {
        let path = read_string(env, &path);
        let expected = read_string(env, &expected_format);
        let name = read_string(env, &display_name);
        match henka_core::validate_output(&path, &expected, if name.is_empty() { None } else { Some(&name) }) {
            Ok(validated) => json!({
                "success": true,
                "format": validated.format,
                "label": validated.label,
                "bytes": validated.bytes,
                "validation": validated.validation
            }),
            Err(err) => json!({ "success": false, "error": error_value(err) }),
        }
    })
}

#[no_mangle]
pub extern "system" fn Java_com_henka_app_nativebridge_NativeCore_nativeListArchive(
    mut env: JNIEnv,
    _class: JClass,
    path: JString,
    display_name: JString,
    limit: jint,
) -> jstring {
    safe_call(&mut env, |env| {
        let path = read_string(env, &path);
        let name = read_string(env, &display_name);
        let listing = henka_core::list_archive_safe(&path, &name, limit.max(1) as usize);
        let envelope = match listing {
            Ok(listing) => ListEnvelope { success: true, listing: Some(listing), error: None },
            Err(error) => ListEnvelope { success: false, listing: None, error: Some(error) },
        };
        serde_json::to_value(envelope).unwrap_or_else(|_| json!({ "success": false }))
    })
}
