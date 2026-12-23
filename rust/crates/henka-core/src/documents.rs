use crate::error::{CoreError, CoreResult};
use crate::formats;
use crate::model::ConvertRequest;
use crate::util::{decode_text_bytes, html_escape, read_text_file, title_from_name};
use crate::ModuleOutcome;
use calamine::{open_workbook_auto, Data, Reader};
use pulldown_cmark::{html, Event, Options, Parser};
use rust_xlsxwriter::{Color, Format, FormatBorder, Workbook};
use serde_json::json;
use std::fs;
use std::io::Write;
use std::path::Path;

pub const MAX_SHEET_BYTES: u64 = 50 * 1024 * 1024;
const MAX_XLSX_ROWS: usize = 1_048_576;
const MAX_COLUMNS: usize = 16_384;

fn page_css() -> &'static str {
    r#"
:root { color-scheme: light; }
* { box-sizing: border-box; }
html { background: #ffffff; }
body {
  margin: 0;
  padding: 0;
  color: #162033;
  background: #ffffff;
  font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, "Noto Sans", "Noto Sans CJK SC", "Noto Sans JP", sans-serif;
  font-size: 11pt;
  line-height: 1.58;
  overflow-wrap: anywhere;
}
main { max-width: 100%; }
h1, h2, h3, h4, h5, h6 {
  color: #0e1b3a;
  line-height: 1.25;
  margin: 1.25em 0 0.5em;
  page-break-after: avoid;
  break-after: avoid;
}
h1 { font-size: 23pt; margin-top: 0; letter-spacing: -0.015em; border-bottom: 2px solid #2457d6; padding-bottom: 0.28em; }
h2 { font-size: 16.5pt; margin-top: 1.4em; padding-bottom: 0.18em; border-bottom: 1px solid #d7e0f2; }
h3 { font-size: 13pt; }
h4, h5, h6 { font-size: 11.5pt; }
p { margin: 0.55em 0 0.75em; }
a { color: #1749b8; text-decoration: underline; text-underline-offset: 2px; }
code, kbd, samp {
  font-family: "SFMono-Regular", Consolas, "Roboto Mono", "Noto Sans Mono", monospace;
  font-size: 0.9em;
  background: #f2f5fa;
  border: 1px solid #dde5f2;
  border-radius: 4px;
  padding: 0.08em 0.32em;
}
pre {
  background: #f5f7fb;
  border: 1px solid #dbe3f0;
  border-radius: 7px;
  padding: 10px 12px;
  overflow-x: auto;
  white-space: pre-wrap;
  word-break: break-word;
  page-break-inside: avoid;
  break-inside: avoid;
  font-size: 9.5pt;
  line-height: 1.48;
}
pre code { background: transparent; border: 0; padding: 0; font-size: inherit; }
pre.plaintext {
  font-family: "SFMono-Regular", Consolas, "Roboto Mono", "Noto Sans Mono", "Noto Sans Mono CJK SC", monospace;
  font-size: 10pt;
  line-height: 1.52;
  background: #ffffff;
  border: 0;
  border-left: 3px solid #2457d6;
  border-radius: 0;
  padding: 2px 0 2px 14px;
  white-space: pre-wrap;
  page-break-inside: auto;
  break-inside: auto;
}
blockquote {
  margin: 0.8em 0;
  padding: 0.2em 1em;
  border-left: 4px solid #9db4e8;
  color: #33415c;
  background: #f7f9fd;
}
table {
  border-collapse: collapse;
  width: 100%;
  margin: 0.9em 0 1.1em;
  font-size: 9.8pt;
  line-height: 1.42;
}
th, td { border: 1px solid #c9d5e8; padding: 6px 8px; text-align: left; vertical-align: top; }
th { background: #edf2fb; color: #10224a; font-weight: 700; }
tr:nth-child(even) td { background: #fafbfe; }
thead { display: table-header-group; }
tr { page-break-inside: avoid; break-inside: avoid; }
img { max-width: 100%; height: auto; }
hr { border: 0; border-top: 1px solid #d7e0f2; margin: 1.5em 0; }
ul, ol { padding-left: 1.6em; margin: 0.5em 0 0.8em; }
li { margin: 0.22em 0; }
li > p { margin: 0.25em 0; }
.task-list-item { list-style: none; }
.task-list-item input { margin-right: 0.45em; }
.footnote-definition { font-size: 9.5pt; color: #3b4963; border-top: 1px solid #d7e0f2; margin-top: 1.2em; padding-top: 0.5em; }
.footnote-definition-label { font-weight: 700; margin-right: 0.4em; }
.doc-footer-note { display: none; }
"#
}

fn html_document(title: &str, body: &str) -> String {
    format!(
        "<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">\n<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; img-src data:; style-src 'unsafe-inline';\">\n<title>{}</title>\n<style>{}</style>\n</head>\n<body>\n<main>\n{}</main>\n</body>\n</html>\n",
        html_escape(title),
        page_css(),
        body
    )
}

fn render_markdown_to_body(markdown: &str) -> String {
    let mut options = Options::empty();
    options.insert(Options::ENABLE_TABLES);
    options.insert(Options::ENABLE_STRIKETHROUGH);
    options.insert(Options::ENABLE_TASKLISTS);
    options.insert(Options::ENABLE_FOOTNOTES);
    let parser = Parser::new_ext(markdown, options);
    // Raw HTML in Markdown is escaped as plain text; Henka never emits untrusted HTML into the
    // WebView print pipeline.
    let safe_parser = parser.map(|event| match event {
        Event::Html(text) => Event::Text(text),
        Event::InlineHtml(text) => Event::Text(text),
        other => other,
    });
    let mut body = String::with_capacity(markdown.len() + markdown.len() / 4 + 256);
    html::push_html(&mut body, safe_parser);
    body
}

/// Prepare self-contained HTML for Markdown or plain text. HTML output and the WebView print
/// pipeline both consume the returned document. `output_html` may be a temporary path; the
/// caller commits it.
pub fn prepare_html(
    input_path: &Path,
    input_format: &str,
    display_name: &str,
    output_html: &Path,
) -> CoreResult<(u64, Vec<String>, String)> {
    let fmt = formats::normalize_id(input_format);
    if fmt != "md" && fmt != "txt" {
        return Err(CoreError::unsupported(format!(
            "HTML preparation supports Markdown and plain text only, not {}.",
            formats::label(&fmt)
        )));
    }
    if !input_path.is_file() {
        return Err(CoreError::new("INPUT_NOT_FOUND", format!("Input file does not exist: {}", input_path.display())));
    }
    let (text, encoding) = read_text_file(input_path)?;
    let title = title_from_name(display_name);
    let mut warnings = Vec::new();
    if text.contains('\u{FFFD}') {
        warnings.push("Some characters could not be decoded and were replaced with '�'. The file may not be valid UTF-8/UTF-16 text.".into());
    }
    if encoding == "UTF-16 LE" || encoding == "UTF-16 BE" {
        warnings.push(format!("Decoded text using {encoding} byte-order mark."));
    }
    let body = if fmt == "md" {
        render_markdown_to_body(&text)
    } else {
        format!("<h1>{}</h1>\n<pre class=\"plaintext\">{}</pre>\n", html_escape(&title), html_escape(&text))
    };
    let doc = html_document(&title, &body);
    fs::write(output_html, doc.as_bytes()).map_err(|e| CoreError::io("Cannot write HTML document", e))?;
    let bytes = fs::metadata(output_html).map(|m| m.len()).unwrap_or(0);
    if bytes == 0 {
        return Err(CoreError::new("VALIDATION_FAILED", "Prepared HTML document is empty."));
    }
    Ok((bytes, warnings, title))
}

/// Write a single row of spreadsheet data to CSV.
fn csv_cell_to_string(cell: &Data) -> String {
    match cell {
        Data::Empty => String::new(),
        Data::String(s) => s.clone(),
        Data::Int(i) => i.to_string(),
        Data::Float(f) => {
            if f.is_finite() && f.fract() == 0.0 && f.abs() < 1e15 {
                format!("{}", *f as i64)
            } else if f.is_finite() {
                // Trim floating point noise without scientific notation for normal values.
                let s = format!("{f}");
                s
            } else {
                String::new()
            }
        }
        Data::Bool(b) => if *b { "TRUE".into() } else { "FALSE".into() },
        Data::DateTime(dt) => format!("{}", dt.as_f64()),
        Data::DateTimeIso(s) => s.clone(),
        Data::DurationIso(s) => s.clone(),
        Data::Error(e) => format!("#{e:?}"),
    }
}

/// Convert the first worksheet of an XLSX/XLS workbook to UTF-8 CSV.
fn workbook_to_csv(input: &Path, temp_out: &Path, progress: &dyn Fn(u8, &str), cancelled: &dyn Fn() -> bool) -> CoreResult<ModuleOutcome> {
    progress(15, "Opening workbook");
    let mut workbook = open_workbook_auto(input)
        .map_err(|e| CoreError::new("DECODE_FAILED", format!("Cannot open spreadsheet: {e}")))?;
    let sheet_names = workbook.sheet_names();
    if sheet_names.is_empty() {
        return Err(CoreError::new("DECODE_FAILED", "The workbook contains no worksheets."));
    }
    let sheet = sheet_names[0].clone();
    let range = workbook
        .worksheet_range(&sheet)
        .map_err(|e| CoreError::new("DECODE_FAILED", format!("Cannot read worksheet '{sheet}': {e}")))?;
    if cancelled() {
        return Err(CoreError::cancelled());
    }
    progress(45, "Exporting cells");
    let mut warnings = Vec::new();
    if sheet_names.len() > 1 {
        warnings.push(format!(
            "Only the first worksheet ('{sheet}') was exported; {} other sheet(s) were ignored.",
            sheet_names.len() - 1
        ));
    }
    let (height, width) = range.get_size();
    if height > MAX_XLSX_ROWS || width > MAX_COLUMNS {
        return Err(CoreError::new(
            "FILE_TOO_LARGE",
            format!("Worksheet is {height}×{width} cells, exceeding the supported {}×{} limit.", MAX_XLSX_ROWS, MAX_COLUMNS),
        ));
    }
    let mut writer = csv::WriterBuilder::new()
        .has_headers(false)
        .flexible(true)
        .from_path(temp_out)
        .map_err(|e| CoreError::io("Cannot create CSV output", e))?;
    let mut rows = 0usize;
    let mut cancelled_early = false;
    for (idx, row) in range.rows().enumerate() {
        if idx % 2048 == 0 {
            if cancelled() {
                cancelled_early = true;
                break;
            }
            let pct = 45 + ((idx as u64 * 45) / (height.max(1) as u64)) as u8;
            progress(pct.min(90), "Exporting cells");
        }
        let mut cells: Vec<String> = row.iter().map(csv_cell_to_string).collect();
        while cells.last().map(|c| c.is_empty()).unwrap_or(false) {
            cells.pop();
        }
        writer
            .write_record(&cells)
            .map_err(|e| CoreError::io("Cannot write CSV output", e))?;
        rows += 1;
    }
    writer.flush().map_err(|e| CoreError::io("Cannot finalize CSV output", e))?;
    if cancelled_early {
        return Err(CoreError::cancelled());
    }
    warnings.push("Formula cells were exported as their cached values; dates and times were exported as numeric serial values.".into());
    let bytes = fs::metadata(temp_out).map(|m| m.len()).unwrap_or(0);
    let validation = format!("CSV written with {rows} row(s) from worksheet '{sheet}'");
    Ok(ModuleOutcome {
        output_bytes: bytes,
        warnings,
        validation,
        metadata: json!({
            "sheetName": sheet,
            "sheetCount": sheet_names.len(),
            "rows": rows,
            "columns": width,
        }),
    })
}

fn detect_delimiter(text: &str, display_name: &str) -> u8 {
    let lower = display_name.to_ascii_lowercase();
    if lower.ends_with(".tsv") {
        return b'\t';
    }
    let first_line: String = text.lines().next().unwrap_or("").chars().take(4096).collect();
    let commas = first_line.matches(',').count();
    let tabs = first_line.matches('\t').count();
    let semis = first_line.matches(';').count();
    if tabs > commas && tabs >= semis && tabs > 0 {
        b'\t'
    } else if semis > commas && semis > tabs && semis > 0 {
        b';'
    } else {
        b','
    }
}

fn looks_numeric(cell: &str) -> bool {
    if cell.is_empty() || cell.len() > 32 {
        return false;
    }
    if cell.trim() != cell {
        return false;
    }
    // Preserve identifiers like ZIP codes, phone numbers, and 0-padded values as text.
    let leading_zero = cell.starts_with('0') && cell.len() > 1 && !cell[1..].starts_with('.');
    if leading_zero || cell.starts_with('+') {
        return false;
    }
    // Avoid converting very long digit strings that would lose precision.
    let digit_count = cell.chars().filter(|c| c.is_ascii_digit()).count();
    if digit_count > 15 {
        return false;
    }
    matches!(cell.parse::<f64>(), Ok(v) if v.is_finite())
}

fn sanitize_sheet_name(name: &str) -> String {
    let cleaned: String = name
        .chars()
        .filter(|c| !matches!(c, '[' | ']' | ':' | '*' | '?' | '/' | '\\') && !c.is_control())
        .collect();
    let trimmed = cleaned.trim().trim_matches('\'').trim();
    let limited: String = trimmed.chars().take(31).collect();
    if limited.is_empty() {
        "Sheet1".into()
    } else {
        limited
    }
}

/// Convert CSV/TSV text into a styled XLSX workbook.
fn csv_to_workbook(input: &Path, display_name: &str, temp_out: &Path, progress: &dyn Fn(u8, &str), cancelled: &dyn Fn() -> bool) -> CoreResult<ModuleOutcome> {
    let meta = fs::metadata(input).map_err(|e| CoreError::io("Cannot read CSV", e))?;
    if meta.len() > MAX_SHEET_BYTES {
        return Err(CoreError::new(
            "FILE_TOO_LARGE",
            format!("CSV files larger than {} MiB are not supported.", MAX_SHEET_BYTES / (1024 * 1024)),
        ));
    }
    let bytes = fs::read(input).map_err(|e| CoreError::io("Cannot read CSV", e))?;
    let (text, _encoding) = decode_text_bytes(&bytes);
    let delimiter = detect_delimiter(&text, display_name);
    let mut warnings = Vec::new();
    if text.contains('\u{FFFD}') {
        warnings.push("Some characters could not be decoded and were replaced with '�'. The file may not be UTF-8/UTF-16.".into());
    }
    if delimiter != b',' {
        warnings.push(format!(
            "Delimiter auto-detected as {}.",
            if delimiter == b'\t' { "tab" } else { "semicolon" }
        ));
    }
    progress(25, "Reading CSV rows");
    let mut reader = csv::ReaderBuilder::new()
        .has_headers(false)
        .flexible(true)
        .delimiter(delimiter)
        .from_reader(text.as_bytes());

    let mut workbook = Workbook::new();
    let title = title_from_name(display_name);
    let sheet_name = sanitize_sheet_name(&title);
    let header_format = Format::new()
        .set_bold()
        .set_background_color(Color::RGB(0xE8F0FE))
        .set_font_color(Color::RGB(0x10224A))
        .set_border_bottom(FormatBorder::Thin);
    let mut total_rows = 0usize;
    let mut max_cols = 0usize;
    {
        let worksheet = workbook.add_worksheet();
        worksheet
            .set_name(&sheet_name)
            .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot name worksheet: {e}")))?;
        for (row_idx, record) in reader.records().enumerate() {
            if row_idx > 0 && row_idx % 2048 == 0 {
                if cancelled() {
                    return Err(CoreError::cancelled());
                }
                progress(40, "Writing workbook");
            }
            let record = record.map_err(|e| CoreError::invalid_input(format!("CSV parse error on row {}: {e}", row_idx + 1)))?;
            if row_idx >= MAX_XLSX_ROWS {
                return Err(CoreError::new(
                    "FILE_TOO_LARGE",
                    format!("CSV has more than {MAX_XLSX_ROWS} rows, the XLSX limit."),
                ));
            }
            if record.len() > MAX_COLUMNS {
                return Err(CoreError::new(
                    "FILE_TOO_LARGE",
                    format!("CSV row {} has more than {MAX_COLUMNS} columns, the XLSX limit.", row_idx + 1),
                ));
            }
            max_cols = max_cols.max(record.len());
            for (col_idx, cell) in record.iter().enumerate() {
                let col = col_idx as u16;
                if row_idx == 0 {
                    worksheet
                        .write_string_with_format(0, col, cell, &header_format)
                        .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot write header cell: {e}")))?;
                } else if looks_numeric(cell) {
                    let number: f64 = cell.parse().unwrap_or(0.0);
                    worksheet
                        .write_number(row_idx as u32, col, number)
                        .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot write cell: {e}")))?;
                } else if !cell.is_empty() {
                    worksheet
                        .write_string(row_idx as u32, col, cell)
                        .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot write cell: {e}")))?;
                }
            }
            total_rows += 1;
        }
        if total_rows > 0 {
            worksheet
                .set_freeze_panes(1, 0)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot freeze header row: {e}")))?;
        }
        if max_cols > 0 {
            let width = ((max_cols.min(8) as f64) * 2.0 + 8.0).clamp(10.0, 28.0) as f64;
            // Column widths are intentionally left at spreadsheet defaults; autofit is slow for
            // large sheets and not required for correctness.
            let _ = width;
        }
    }
    if cancelled() {
        return Err(CoreError::cancelled());
    }
    progress(80, "Saving workbook");
    workbook
        .save(temp_out)
        .map_err(|e| CoreError::new("ENCODE_FAILED", format!("Cannot save XLSX workbook: {e}")))?;
    let bytes_out = fs::metadata(temp_out).map(|m| m.len()).unwrap_or(0);
    if bytes_out == 0 {
        return Err(CoreError::new("VALIDATION_FAILED", "The XLSX encoder produced an empty file."));
    }
    // Validate ZIP/OPC structure.
    let file = fs::File::open(temp_out).map_err(|e| CoreError::io("Cannot reopen workbook", e))?;
    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| CoreError::new("VALIDATION_FAILED", format!("Output is not a valid XLSX package: {e}")))?;
    for required in ["[Content_Types].xml", "xl/workbook.xml", "xl/worksheets/sheet1.xml"] {
        if archive.by_name(required).is_err() {
            return Err(CoreError::new("VALIDATION_FAILED", format!("Output XLSX package is missing {required}.")));
        }
    }
    let validation = format!("Output verified as XLSX package ({total_rows} row(s), {max_cols} column(s))");
    Ok(ModuleOutcome {
        output_bytes: bytes_out,
        warnings,
        validation,
        metadata: json!({
            "sheetName": sheet_name,
            "rows": total_rows,
            "columns": max_cols,
            "delimiter": if delimiter == b'\t' { "tab" } else if delimiter == b';' { "semicolon" } else { "comma" },
        }),
    })
}

/// Convert spreadsheet/document pairs executed by the Rust engine.
pub fn convert_document(
    request: &ConvertRequest,
    temp_out: &Path,
    progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<ModuleOutcome> {
    let input = formats::normalize_id(&request.input_format);
    let output = formats::normalize_id(&request.output_format);
    let input_path = Path::new(&request.input_path);
    if !input_path.is_file() {
        return Err(CoreError::new("INPUT_NOT_FOUND", format!("Input file does not exist: {}", request.input_path)));
    }
    match (input.as_str(), output.as_str()) {
        ("md", "html") | ("txt", "html") => {
            progress(20, "Preparing HTML");
            let (bytes, warnings, title) = prepare_html(
                input_path,
                &input,
                if request.display_name.is_empty() { "document" } else { &request.display_name },
                temp_out,
            )?;
            if cancelled() {
                return Err(CoreError::cancelled());
            }
            progress(90, "Verifying output");
            let head = fs::read_to_string(temp_out)
                .map_err(|e| CoreError::io("Cannot verify HTML", e))?;
            if !head.to_ascii_lowercase().contains("<!doctype html>") {
                return Err(CoreError::new("VALIDATION_FAILED", "Generated HTML document is missing its doctype."));
            }
            Ok(ModuleOutcome {
                output_bytes: bytes,
                warnings,
                validation: "Self-contained HTML document verified".into(),
                metadata: json!({ "title": title }),
            })
        }
        ("xlsx", "csv") | ("xls", "csv") => workbook_to_csv(input_path, temp_out, progress, cancelled),
        ("csv", "xlsx") => csv_to_workbook(
            input_path,
            if request.display_name.is_empty() { "spreadsheet.csv" } else { &request.display_name },
            temp_out,
            progress,
            cancelled,
        ),
        _ => Err(CoreError::unsupported(format!(
            "{} → {} is not executed by the Rust document engine.",
            formats::label(&input),
            formats::label(&output)
        ))),
    }
}

/// Write raw bytes for tests and fixtures.
pub fn write_text_for_test(path: &Path, text: &str) {
    let mut f = fs::File::create(path).unwrap();
    f.write_all(text.as_bytes()).unwrap();
}

#[cfg(test)]
mod tests {
    use super::*;

    fn dir(tag: &str) -> std::path::PathBuf {
        let d = std::env::temp_dir().join(format!("henka-doc-test-{}-{tag}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    #[test]
    fn markdown_escapes_raw_html_and_renders_tables() {
        let body = render_markdown_to_body("# Title\n\n<script>alert(1)</script>\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\n~~gone~~\n");
        assert!(!body.contains("<script>"));
        assert!(body.contains("&lt;script&gt;"));
        assert!(body.contains("<table>"));
        assert!(body.contains("<h1>Title</h1>"));
        assert!(body.contains("<del>gone</del>"));
    }

    #[test]
    fn prepare_html_document() {
        let d = dir("md");
        let input = d.join("note.md");
        write_text_for_test(&input, "# Hello\n\nThis is **bold**.\n");
        let out = d.join("note.html");
        let (bytes, _warnings, title) = prepare_html(&input, "md", "note.md", &out).unwrap();
        assert!(bytes > 500);
        assert_eq!(title, "note");
        let html = fs::read_to_string(&out).unwrap();
        assert!(html.contains("<strong>bold</strong>"));
        assert!(html.contains("Content-Security-Policy"));
    }

    #[test]
    fn csv_roundtrip_through_xlsx() {
        let d = dir("csv");
        let input = d.join("data.csv");
        write_text_for_test(&input, "name,amount,zip\nAlice,12.5,00123\nBob,3,10001\n");
        let noop = |_p: u8, _s: &str| {};
        let never = || false;
        let xlsx = d.join("data.xlsx");
        let mut req = ConvertRequest {
            job_id: "doc-test".into(),
            input_path: input.to_string_lossy().into(),
            output_path: xlsx.to_string_lossy().into(),
            input_format: "csv".into(),
            output_format: "xlsx".into(),
            settings: Default::default(),
            display_name: "data.csv".into(),
            operation: None,
            animated: false,
            pages: 1,
        };
        let res = convert_document(&req, &xlsx, &noop, &never).unwrap();
        assert!(res.output_bytes > 1000);
        assert_eq!(res.metadata["rows"], 3);

        let csv_out = d.join("data-out.csv");
        req.input_path = xlsx.to_string_lossy().into();
        req.output_path = csv_out.to_string_lossy().into();
        req.input_format = "xlsx".into();
        req.output_format = "csv".into();
        req.display_name = "data.xlsx".into();
        let res2 = convert_document(&req, &csv_out, &noop, &never).unwrap();
        let text = fs::read_to_string(&csv_out).unwrap();
        assert!(text.contains("Alice,12.5,00123"), "csv was: {text}");
        assert!(text.contains("Bob,3,10001"));
        assert_eq!(res2.metadata["rows"], 3);
    }

    #[test]
    fn csv_to_xlsx_and_back_preserves_large_numbers_as_text_when_needed() {
        assert!(looks_numeric("12.5"));
        assert!(looks_numeric("-3"));
        assert!(!looks_numeric("00123"));
        assert!(!looks_numeric("+1"));
        assert!(!looks_numeric("12345678901234567"));
        assert!(!looks_numeric("abc"));
    }

    #[test]
    fn tsv_delimiter_is_detected() {
        assert_eq!(detect_delimiter("a\tb\tc\n1\t2\t3\n", "data.txt"), b'\t');
        assert_eq!(detect_delimiter("a;b;c\n1;2;3\n", "data.csv"), b';');
        assert_eq!(detect_delimiter("a,b\n1,2\n", "data.tsv"), b'\t');
    }
}
