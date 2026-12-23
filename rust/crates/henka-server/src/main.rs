//! Henka online conversion server.
//!
//! A deliberately small, dependency-free HTTP/1.1 service that exposes the pure-Rust
//! `henka-core` conversion engine over a single binary upload/download endpoint.
//! It is meant to be self-hosted behind an HTTPS reverse proxy (Caddy, nginx, Traefik).
//! The Flutter client refuses non-HTTPS endpoints outside loopback tests.
//!
//! Protocol (all bodies are raw application/octet-stream):
//!   GET  /healthz
//!   POST /v1/convert
//!     X-Henka-Output: <output format id>          (required)
//!     X-Henka-Settings: <JSON matching Settings>  (optional)
//!     X-Henka-Display-Name: <percent-encoded name>(optional)
//!     X-Henka-Animated: true|false                (optional)
//!     X-Henka-Pages: <u32>                        (optional)
//!     X-Henka-Token: <token>  or  Authorization: Bearer <token>
//!
//! Privacy properties:
//! * Uploaded bytes and converted output live only in a per-request temporary directory.
//! * That directory is removed before the HTTP response is written, and stale directories
//!   from a previous crash are swept at startup.
//! * Passwords (encrypted archives) are refused online; use on-device conversion.
//! * Tokens and file contents are never logged.

use henka_core::model::{ConvertRequest, Settings};
use henka_core::planner::{self, PlanOptions};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::env;
use std::fs;
use std::io::{Read, Write};
use std::net::{SocketAddr, TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use std::sync::Arc;
use std::thread;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

const VERSION: &str = env!("CARGO_PKG_VERSION");
const MAX_HEADER_BYTES: usize = 16 * 1024;
const MAX_CONCURRENT: usize = 8;
const TEMP_PREFIX: &str = "henka-server-";

static REQUEST_COUNTER: AtomicU64 = AtomicU64::new(0);
static ACTIVE_CONNECTIONS: AtomicUsize = AtomicUsize::new(0);

#[derive(Clone, Debug)]
struct ServerConfig {
    max_upload_bytes: u64,
    access_token: Option<String>,
    temp_root: PathBuf,
}

struct TempWorkspace {
    path: PathBuf,
}

impl TempWorkspace {
    fn create(root: &Path) -> std::io::Result<Self> {
        fs::create_dir_all(root)?;
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_nanos())
            .unwrap_or(0);
        let serial = REQUEST_COUNTER.fetch_add(1, Ordering::SeqCst);
        let path = root.join(format!(
            "{}{}-{}-{}",
            TEMP_PREFIX,
            std::process::id(),
            nanos,
            serial
        ));
        fs::create_dir_all(&path)?;
        Ok(Self { path })
    }
}

impl Drop for TempWorkspace {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.path);
    }
}

struct Response {
    status: u16,
    content_type: String,
    headers: Vec<(String, String)>,
    body: Vec<u8>,
}

impl Response {
    fn json(status: u16, value: Value) -> Self {
        Self {
            status,
            content_type: "application/json; charset=utf-8".into(),
            headers: Vec::new(),
            body: value.to_string().into_bytes(),
        }
    }

    fn error(status: u16, code: &str, message: impl Into<String>) -> Self {
        Self::json(
            status,
            json!({ "ok": false, "error": { "code": code, "message": message.into() } }),
        )
    }

    fn binary(format: &str, ext: &str, bytes: Vec<u8>, validation: &str, warnings: &[String]) -> Self {
        Self {
            status: 200,
            content_type: "application/octet-stream".into(),
            headers: vec![
                (
                    "Content-Disposition".into(),
                    format!("attachment; filename=\"converted.{ext}\""),
                ),
                ("X-Henka-Output-Format".into(), format.to_string()),
                ("X-Henka-Engine".into(), "online-rust".into()),
                ("X-Henka-Validation".into(), sanitize_header(validation)),
                (
                    "X-Henka-Warnings".into(),
                    percent_encode(&serde_json::to_string(warnings).unwrap_or_else(|_| "[]".into())),
                ),
                ("X-Henka-Bytes".into(), bytes.len().to_string()),
            ],
            body: bytes,
        }
    }
}

fn reason_phrase(status: u16) -> &'static str {
    match status {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        405 => "Method Not Allowed",
        411 => "Length Required",
        413 => "Payload Too Large",
        415 => "Unsupported Media Type",
        422 => "Unprocessable Entity",
        500 => "Internal Server Error",
        504 => "Gateway Timeout",
        _ => "Error",
    }
}

fn sanitize_header(value: &str) -> String {
    value
        .chars()
        .map(|c| {
            if c.is_ascii_graphic() || c == ' ' {
                c
            } else {
                ' '
            }
        })
        .take(600)
        .collect::<String>()
        .trim()
        .to_string()
}

fn percent_encode(value: &str) -> String {
    let mut out = String::new();
    for b in value.bytes() {
        let keep = b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~');
        if keep {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn percent_decode(value: &str) -> String {
    let bytes = value.as_bytes();
    let mut out: Vec<u8> = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok();
            if let Some(byte) = hex.and_then(|h| u8::from_str_radix(h, 16).ok()) {
                out.push(byte);
                i += 3;
                continue;
            }
        }
        out.push(bytes[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

fn authorized(headers: &HashMap<String, String>, token: Option<&str>) -> bool {
    let Some(expected) = token else {
        return true;
    };
    if expected.is_empty() {
        return true;
    }
    let provided = headers
        .get("x-henka-token")
        .map(|s| s.as_str())
        .or_else(|| {
            headers
                .get("authorization")
                .and_then(|s| s.strip_prefix("Bearer ").or_else(|| s.strip_prefix("bearer ")))
        })
        .unwrap_or("");
    constant_time_eq(provided.as_bytes(), expected.as_bytes())
}

fn read_head(stream: &mut TcpStream) -> Result<(String, String, HashMap<String, String>, Vec<u8>), Response> {
    let mut buffer: Vec<u8> = Vec::with_capacity(2048);
    let mut chunk = [0u8; 2048];
    let header_end;
    loop {
        match stream.read(&mut chunk) {
            Ok(0) => return Err(Response::error(400, "BAD_REQUEST", "Connection closed before headers were complete.")),
            Ok(n) => buffer.extend_from_slice(&chunk[..n]),
            Err(e) => {
                return Err(Response::error(
                    504,
                    "REQUEST_TIMEOUT",
                    format!("Could not read request headers: {e}"),
                ))
            }
        }
        if let Some(pos) = buffer.windows(4).position(|w| w == b"\r\n\r\n") {
            header_end = pos + 4;
            break;
        }
        if buffer.len() > MAX_HEADER_BYTES {
            return Err(Response::error(400, "HEADERS_TOO_LARGE", "Request headers exceed 16 KiB."));
        }
    }
    if header_end > MAX_HEADER_BYTES {
        return Err(Response::error(400, "HEADERS_TOO_LARGE", "Request headers exceed 16 KiB."));
    }
    let head = String::from_utf8_lossy(&buffer[..header_end - 4]).into_owned();
    let leftover = buffer[header_end..].to_vec();
    let mut lines = head.split("\r\n");
    let request_line = lines.next().unwrap_or("");
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("").to_ascii_uppercase();
    let target = parts.next().unwrap_or("").to_string();
    if method.is_empty() || target.is_empty() {
        return Err(Response::error(400, "BAD_REQUEST", "Malformed HTTP request line."));
    }
    let mut headers: HashMap<String, String> = HashMap::new();
    for line in lines {
        if let Some((name, value)) = line.split_once(':') {
            let key = name.trim().to_ascii_lowercase();
            let value = value.trim().to_string();
            headers
                .entry(key)
                .and_modify(|existing| {
                    existing.push_str(", ");
                    existing.push_str(&value);
                })
                .or_insert(value);
        }
    }
    Ok((method, target, headers, leftover))
}

fn read_body(
    stream: &mut TcpStream,
    headers: &HashMap<String, String>,
    leftover: Vec<u8>,
    max_bytes: u64,
) -> Result<Vec<u8>, Response> {
    if headers
        .get("transfer-encoding")
        .map(|v| v.to_ascii_lowercase().contains("chunked"))
        .unwrap_or(false)
    {
        return Err(Response::error(
            400,
            "CHUNKED_NOT_SUPPORTED",
            "Send Content-Length with a raw application/octet-stream body.",
        ));
    }
    let length = headers
        .get("content-length")
        .and_then(|v| v.trim().parse::<u64>().ok())
        .ok_or_else(|| {
            Response::error(411, "LENGTH_REQUIRED", "Content-Length header is required.")
        })?;
    if length > max_bytes {
        return Err(Response::error(
            413,
            "PAYLOAD_TOO_LARGE",
            format!("Upload exceeds the server limit of {} bytes.", max_bytes),
        ));
    }
    if leftover.len() as u64 > length {
        return Err(Response::error(400, "BAD_REQUEST", "Request body is longer than Content-Length."));
    }
    if headers
        .get("expect")
        .map(|v| v.to_ascii_lowercase().contains("100-continue"))
        .unwrap_or(false)
    {
        let _ = stream.write_all(b"HTTP/1.1 100 Continue\r\n\r\n");
        let _ = stream.flush();
    }
    let mut body = leftover;
    let mut remaining = length.saturating_sub(body.len() as u64) as usize;
    let mut chunk = [0u8; 16 * 1024];
    while remaining > 0 {
        let want = remaining.min(chunk.len());
        match stream.read(&mut chunk[..want]) {
            Ok(0) => return Err(Response::error(400, "INCOMPLETE_BODY", "Upload ended before Content-Length bytes were received.")),
            Ok(n) => {
                body.extend_from_slice(&chunk[..n]);
                remaining -= n;
            }
            Err(e) => {
                return Err(Response::error(
                    504,
                    "REQUEST_TIMEOUT",
                    format!("Upload was interrupted: {e}"),
                ))
            }
        }
    }
    Ok(body)
}

fn safe_display_name(raw: &str) -> String {
    let decoded = percent_decode(raw);
    let cleaned: String = decoded
        .chars()
        .map(|c| match c {
            '/' | '\\' | '\0' | '\r' | '\n' | '\t' => '_',
            c if c.is_control() => '_',
            c => c,
        })
        .take(120)
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        "upload".into()
    } else {
        trimmed.to_string()
    }
}

fn header<'a>(headers: &'a HashMap<String, String>, key: &str) -> Option<&'a str> {
    headers.get(key).map(|s| s.trim())
}

fn convert_request(headers: &HashMap<String, String>, body: &[u8], config: &ServerConfig) -> Response {
    let output = match header(headers, "x-henka-output") {
        Some(v) if !v.is_empty() && v.chars().all(|c| c.is_ascii_alphanumeric()) => v.to_ascii_lowercase(),
        _ => {
            return Response::error(
                400,
                "INVALID_REQUEST",
                "X-Henka-Output header with an output format id is required.",
            )
        }
    };
    let display_name = header(headers, "x-henka-display-name")
        .map(safe_display_name)
        .unwrap_or_else(|| "upload".into());

    let operation = header(headers, "x-henka-operation").unwrap_or("convert");
    if operation.eq_ignore_ascii_case("extract") {
        return Response::error(
            422,
            "ONLINE_EXTRACT_UNSUPPORTED",
            "Archive extraction returns a folder and is only available on-device.",
        );
    }

    let settings: Settings = match header(headers, "x-henka-settings") {
        None | Some("") => Settings::default(),
        Some(raw) => match serde_json::from_str::<Settings>(raw) {
            Ok(s) => s,
            Err(e) => {
                return Response::error(400, "INVALID_REQUEST", format!("X-Henka-Settings is not valid Settings JSON: {e}"))
            }
        },
    };
    if settings
        .password
        .as_deref()
        .map(|p| !p.is_empty())
        .unwrap_or(false)
    {
        return Response::error(
            422,
            "ONLINE_PASSWORD_NOT_SUPPORTED",
            "Encrypted archives and their passwords must stay on-device.",
        );
    }

    if body.is_empty() {
        return Response::error(400, "EMPTY_BODY", "The upload body is empty.");
    }
    let animated_header = header(headers, "x-henka-animated")
        .map(|v| v.eq_ignore_ascii_case("true") || v == "1")
        .unwrap_or(false);
    let pages = header(headers, "x-henka-pages")
        .and_then(|v| v.parse::<u32>().ok())
        .filter(|v| *v > 0)
        .unwrap_or(1);

    let workspace = match TempWorkspace::create(&config.temp_root) {
        Ok(w) => w,
        Err(e) => {
            return Response::error(
                500,
                "TEMP_DIR_UNAVAILABLE",
                format!("Server could not create a temporary workspace: {e}"),
            )
        }
    };
    let input_path = workspace.path.join("input.bin");
    if let Err(e) = fs::write(&input_path, body) {
        return Response::error(500, "TEMP_WRITE_FAILED", format!("Server could not stage the upload: {e}"));
    }
    let input_string = input_path.to_string_lossy().into_owned();
    let detected = henka_core::detect(&input_string, Some(&display_name));
    if !detected.supported {
        let reason = detected
            .limitations
            .first()
            .cloned()
            .unwrap_or_else(|| "Henka cannot convert this file type.".into());
        return Response::error(415, "UNSUPPORTED_INPUT", reason);
    }

    let animated = animated_header || detected.animated;
    let pages = pages.max(detected.pages.max(1));
    let opts = PlanOptions {
        animated,
        lossless: settings.lossless.unwrap_or(false),
        pages,
        operation: None,
    };
    let plan = planner::plan(&detected.format, &output, &opts);
    if !plan.supported {
        return Response::error(
            422,
            "UNSUPPORTED_CONVERSION",
            if plan.reason.is_empty() {
                "This conversion is not supported.".into()
            } else {
                plan.reason
            },
        );
    }
    if plan.engine != "rust" {
        return Response::error(
            422,
            "ONLINE_ENGINE_UNAVAILABLE",
            format!(
                "{} conversion needs an Android platform engine (FFmpegKit/WebView) and is available on-device only.",
                plan.output_label
            ),
        );
    }
    let ext = if plan.output_extension.is_empty() {
        output.clone()
    } else {
        plan.output_extension.clone()
    };
    let output_path = workspace.path.join(format!("output.{ext}"));
    let serial = REQUEST_COUNTER.fetch_add(1, Ordering::SeqCst);
    let request = ConvertRequest {
        job_id: format!("online-{}-{serial}", std::process::id()),
        input_path: input_string,
        output_path: output_path.to_string_lossy().into_owned(),
        input_format: detected.format.clone(),
        output_format: output.clone(),
        settings,
        display_name: display_name.clone(),
        operation: None,
        animated,
        pages,
    };
    let outcome = henka_core::convert_tracked(&request);
    if !outcome.success {
        let err = outcome.error.unwrap_or_else(|| {
            henka_core::error::CoreError::new("CONVERT_FAILED", "Conversion failed.")
        });
        let status = if err.code.starts_with("UNSUPPORTED") || err.code.starts_with("INVALID") || err.code.starts_with("INPUT") {
            422
        } else {
            500
        };
        return Response::error(status, &err.code, err.message);
    }
    let bytes = match fs::read(&output_path) {
        Ok(b) if !b.is_empty() => b,
        Ok(_) => return Response::error(500, "VALIDATION_FAILED", "The engine produced an empty output."),
        Err(e) => return Response::error(500, "OUTPUT_READ_FAILED", format!("Server could not read the converted output: {e}")),
    };
    // `workspace` is dropped at the end of this function, deleting input and output copies
    // before the response body is written to the socket.
    Response::binary(&output, &ext, bytes, &outcome.validation, &outcome.warnings)
}

/// Upper bound on how much of a rejected upload Henka will read and discard before replying.
/// Closing a socket that still has unread request bytes makes Linux send RST, which can make
/// the client see a connection reset instead of the useful 401/413 response. Draining typical
/// rejected uploads lets the client read the error; huge uploads are cut off quickly.
const MAX_DRAIN_BYTES: u64 = 32 * 1024 * 1024;

fn drain_body_best_effort(stream: &mut TcpStream, headers: &HashMap<String, String>, leftover: &[u8]) {
    let Some(length) = headers
        .get("content-length")
        .and_then(|v| v.trim().parse::<u64>().ok())
    else {
        return;
    };
    if length > MAX_DRAIN_BYTES || leftover.len() as u64 >= length {
        return;
    }
    let mut remaining = length - leftover.len() as u64;
    let started = Instant::now();
    let _ = stream.set_read_timeout(Some(Duration::from_millis(250)));
    let mut chunk = [0u8; 16 * 1024];
    while remaining > 0 && started.elapsed() < Duration::from_millis(1500) {
        let want = remaining.min(chunk.len() as u64) as usize;
        match stream.read(&mut chunk[..want]) {
            Ok(0) => break,
            Ok(n) => remaining -= n as u64,
            Err(_) => break,
        }
    }
    let _ = stream.set_read_timeout(Some(Duration::from_secs(20)));
}

fn serve_connection(mut stream: TcpStream, config: Arc<ServerConfig>) {
    let started = Instant::now();
    let _ = stream.set_read_timeout(Some(Duration::from_secs(20)));
    let _ = stream.set_write_timeout(Some(Duration::from_secs(20)));
    let mut log_method = "-".to_string();
    let mut log_path = "-".to_string();
    let response = match read_head(&mut stream) {
        Ok((method, target, headers, leftover)) => {
            log_method = method.clone();
            log_path = target.split('?').next().unwrap_or("/").to_string();
            let path = log_path.clone();
            let mut body_consumed = false;
            let response = if method == "GET" && path == "/healthz" {
                Response::json(
                    200,
                    json!({
                        "ok": true,
                        "status": "ok",
                        "service": "henka-server",
                        "version": VERSION,
                        "core": format!("henka-core/{}", henka_core::version()),
                        "maxUploadBytes": config.max_upload_bytes,
                        "authRequired": config.access_token.as_deref().map(|t| !t.is_empty()).unwrap_or(false)
                    }),
                )
            } else if path == "/v1/convert" {
                if method != "POST" {
                    Response::error(405, "METHOD_NOT_ALLOWED", "Use POST /v1/convert.")
                } else if !authorized(&headers, config.access_token.as_deref()) {
                    Response::error(401, "UNAUTHORIZED", "A valid access token is required.")
                } else {
                    match read_body(&mut stream, &headers, leftover.clone(), config.max_upload_bytes) {
                        Ok(body) => {
                            body_consumed = true;
                            convert_request(&headers, &body, &config)
                        }
                        Err(response) => response,
                    }
                }
            } else if path == "/healthz" {
                Response::error(405, "METHOD_NOT_ALLOWED", "Use GET /healthz.")
            } else {
                Response::error(404, "NOT_FOUND", "Unknown endpoint.")
            };
            if !body_consumed && response.status >= 400 {
                drain_body_best_effort(&mut stream, &headers, &leftover);
            }
            response
        }
        Err(response) => response,
    };

    let mut head = format!(
        "HTTP/1.1 {} {}\r\nContent-Type: {}\r\nContent-Length: {}\r\nConnection: close\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\n",
        response.status,
        reason_phrase(response.status),
        response.content_type,
        response.body.len()
    );
    for (name, value) in &response.headers {
        head.push_str(&format!("{name}: {value}\r\n"));
    }
    head.push_str("\r\n");
    let _ = stream.write_all(head.as_bytes());
    let _ = stream.write_all(&response.body);
    let _ = stream.flush();
    eprintln!(
        "{} {} -> {} ({} bytes, {} ms)",
        log_method,
        log_path,
        response.status,
        response.body.len(),
        started.elapsed().as_millis()
    );
}

fn serve(listener: TcpListener, config: ServerConfig) {
    let config = Arc::new(config);
    for incoming in listener.incoming() {
        match incoming {
            Ok(stream) => {
                while ACTIVE_CONNECTIONS.load(Ordering::SeqCst) >= MAX_CONCURRENT {
                    thread::sleep(Duration::from_millis(10));
                }
                ACTIVE_CONNECTIONS.fetch_add(1, Ordering::SeqCst);
                let config = Arc::clone(&config);
                thread::spawn(move || {
                    serve_connection(stream, config);
                    ACTIVE_CONNECTIONS.fetch_sub(1, Ordering::SeqCst);
                });
            }
            Err(e) => eprintln!("accept error: {e}"),
        }
    }
}

fn cleanup_stale(root: &Path) {
    let Ok(entries) = fs::read_dir(root) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name().to_string_lossy().into_owned();
        if name.starts_with(TEMP_PREFIX) {
            let _ = fs::remove_dir_all(entry.path());
        }
    }
}

fn config_from_env() -> (String, ServerConfig) {
    let addr = env::var("HENKA_SERVER_ADDR").unwrap_or_else(|_| "127.0.0.1:8099".into());
    let max_mb = env::var("HENKA_MAX_UPLOAD_MB")
        .ok()
        .and_then(|v| v.parse::<u64>().ok())
        .filter(|v| *v > 0 && *v <= 512)
        .unwrap_or(32);
    let access_token = env::var("HENKA_ACCESS_TOKEN").ok().filter(|t| !t.is_empty());
    let temp_root = env::var("HENKA_SERVER_TEMP_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|_| env::temp_dir().join("henka-server"));
    (
        addr,
        ServerConfig {
            max_upload_bytes: max_mb * 1024 * 1024,
            access_token,
            temp_root,
        },
    )
}

fn main() {
    let (addr, config) = config_from_env();
    if let Err(e) = fs::create_dir_all(&config.temp_root) {
        eprintln!("henka-server: cannot create temp root {}: {e}", config.temp_root.display());
        std::process::exit(1);
    }
    cleanup_stale(&config.temp_root);
    let listener = match TcpListener::bind(&addr) {
        Ok(l) => l,
        Err(e) => {
            eprintln!("henka-server: cannot bind {addr}: {e}");
            std::process::exit(1);
        }
    };
    let local = listener.local_addr().unwrap_or_else(|_| SocketAddr::from(([127, 0, 0, 1], 0)));
    eprintln!(
        "henka-server/{VERSION} listening on http://{local} (max upload {} MiB, auth {}, TLS via reverse proxy)",
        config.max_upload_bytes / (1024 * 1024),
        if config.access_token.is_some() { "required" } else { "off" }
    );
    serve(listener, config);
}

#[cfg(test)]
mod tests {
    use super::*;

    fn temp_root(name: &str) -> PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        env::temp_dir().join(format!("henka-server-test-{name}-{}-{nanos}", std::process::id()))
    }

    fn start(token: Option<&str>, max_bytes: u64, name: &str) -> (SocketAddr, PathBuf) {
        let root = temp_root(name);
        fs::create_dir_all(&root).unwrap();
        let listener = TcpListener::bind("127.0.0.1:0").unwrap();
        let addr = listener.local_addr().unwrap();
        let config = ServerConfig {
            max_upload_bytes: max_bytes,
            access_token: token.map(|s| s.to_string()),
            temp_root: root.clone(),
        };
        thread::spawn(move || serve(listener, config));
        (addr, root)
    }

    fn http(addr: SocketAddr, request: &[u8]) -> (u16, HashMap<String, String>, Vec<u8>) {
        let mut stream = TcpStream::connect(addr).unwrap();
        stream.set_read_timeout(Some(Duration::from_secs(10))).unwrap();
        stream.write_all(request).unwrap();
        stream.flush().unwrap();
        let mut raw = Vec::new();
        stream.read_to_end(&mut raw).unwrap();
        let pos = raw.windows(4).position(|w| w == b"\r\n\r\n").expect("response header terminator");
        let head = String::from_utf8_lossy(&raw[..pos]);
        let mut lines = head.split("\r\n");
        let status = lines
            .next()
            .unwrap()
            .split_whitespace()
            .nth(1)
            .unwrap()
            .parse::<u16>()
            .unwrap();
        let mut headers = HashMap::new();
        for line in lines {
            if let Some((k, v)) = line.split_once(':') {
                headers.insert(k.trim().to_ascii_lowercase(), v.trim().to_string());
            }
        }
        (status, headers, raw[pos + 4..].to_vec())
    }

    fn post(addr: SocketAddr, extra_headers: &str, body: &[u8]) -> (u16, HashMap<String, String>, Vec<u8>) {
        let mut req = format!(
            "POST /v1/convert HTTP/1.1\r\nHost: localhost\r\nContent-Length: {}\r\nContent-Type: application/octet-stream\r\n{extra_headers}\r\n",
            body.len()
        )
        .into_bytes();
        req.extend_from_slice(body);
        http(addr, &req)
    }

    fn png() -> Vec<u8> {
        vec![
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0x02, 0x08, 0x02, 0x00, 0x00,
            0x00, 0xFD, 0xD4, 0x9A, 0x73, 0x00, 0x00, 0x00, 0x10, 0x49, 0x44, 0x41, 0x54, 0x78,
            0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x44, 0x0C, 0x10, 0x0A, 0x00, 0x1F, 0xEE, 0x03,
            0xFD, 0x8B, 0x5F, 0x14, 0xD4, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
            0x42, 0x60, 0x82,
        ]
    }

    fn dir_entries(root: &Path) -> usize {
        fs::read_dir(root).map(|r| r.count()).unwrap_or(0)
    }

    #[test]
    fn healthz_reports_limits_without_secrets() {
        let (addr, _root) = start(Some("top-secret-token"), 1024, "health");
        let (status, headers, body) = http(
            addr,
            b"GET /healthz HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n",
        );
        assert_eq!(status, 200);
        assert!(headers["content-type"].starts_with("application/json"));
        let value: Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(value["ok"], true);
        assert_eq!(value["authRequired"], true);
        assert_eq!(value["maxUploadBytes"], 1024);
        assert!(!String::from_utf8_lossy(&body).contains("top-secret-token"));
    }

    #[test]
    fn converts_png_to_jpg_and_deletes_temp_workspace() {
        let (addr, root) = start(None, 1024 * 1024, "convert");
        let (status, headers, body) = post(
            addr,
            "X-Henka-Output: jpg\r\nX-Henka-Settings: {\"quality\":90,\"background\":\"#FFFFFF\"}\r\nX-Henka-Display-Name: sample.png\r\n",
            &png(),
        );
        assert_eq!(status, 200, "{}", String::from_utf8_lossy(&body));
        assert_eq!(body[0], 0xFF);
        assert_eq!(body[1], 0xD8);
        assert_eq!(headers["x-henka-output-format"], "jpg");
        assert_eq!(headers["x-henka-engine"], "online-rust");
        assert!(!headers["x-henka-validation"].is_empty());
        let warnings: Value =
            serde_json::from_str(&percent_decode(&headers["x-henka-warnings"])).unwrap();
        assert!(warnings.is_array());
        assert!(headers["content-disposition"].contains("converted.jpg"));
        // The request workspace must already be gone once the response is readable.
        assert_eq!(dir_entries(&root), 0);
    }

    #[test]
    fn enforces_auth_limits_and_privacy_rules() {
        let (addr, root) = start(Some("s3cret"), 32, "guard");
        let (status, _, _) = post(addr, "X-Henka-Output: jpg\r\n", &png());
        assert_eq!(status, 401);

        let (status, _, _) = post(
            addr,
            "X-Henka-Output: jpg\r\nX-Henka-Token: wrong\r\n",
            &png(),
        );
        assert_eq!(status, 401);

        let (status, headers, body) = post(
            addr,
            "X-Henka-Output: jpg\r\nX-Henka-Token: s3cret\r\n",
            &png(),
        );
        assert_eq!(status, 413);
        assert_eq!(headers["content-type"], "application/json; charset=utf-8");
        let value: Value = serde_json::from_slice(&body).unwrap();
        assert_eq!(value["error"]["code"], "PAYLOAD_TOO_LARGE");
        assert_eq!(dir_entries(&root), 0);

        let (addr2, _root2) = start(None, 1024 * 1024, "rules");
        let (status, _, body) = post(
            addr2,
            "X-Henka-Output: extract\r\nX-Henka-Operation: extract\r\n",
            &png(),
        );
        assert_eq!(status, 422);
        assert_eq!(serde_json::from_slice::<Value>(&body).unwrap()["error"]["code"], "ONLINE_EXTRACT_UNSUPPORTED");

        let (status, _, body) = post(
            addr2,
            "X-Henka-Output: zip\r\nX-Henka-Settings: {\"password\":\"hunter2\"}\r\n",
            &png(),
        );
        assert_eq!(status, 422);
        assert_eq!(
            serde_json::from_slice::<Value>(&body).unwrap()["error"]["code"],
            "ONLINE_PASSWORD_NOT_SUPPORTED"
        );

        // Lossy WebP needs FFmpegKit on-device; the online server must say so honestly.
        let (status, _, body) = post(
            addr2,
            "X-Henka-Output: webp\r\nX-Henka-Settings: {\"lossless\":false}\r\n",
            &png(),
        );
        assert_eq!(status, 422);
        assert_eq!(
            serde_json::from_slice::<Value>(&body).unwrap()["error"]["code"],
            "ONLINE_ENGINE_UNAVAILABLE"
        );
        assert!(String::from_utf8_lossy(&body).contains("on-device only"));
    }
}
