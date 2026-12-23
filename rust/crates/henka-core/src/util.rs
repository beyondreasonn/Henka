use crate::error::{CoreError, CoreResult};
use std::fs;
use std::io::Read;
use std::path::Path;

/// Maximum bytes read for text decoding in the conversion pipeline (20 MiB).
pub const MAX_TEXT_BYTES: u64 = 20 * 1024 * 1024;

/// Decode a text byte buffer supporting UTF-8 (with/without BOM) and UTF-16 with BOM.
/// Invalid UTF-8 is decoded lossily rather than failing, matching user expectations for
/// legacy text files; binary files are rejected before this function is called.
pub fn decode_text_bytes(bytes: &[u8]) -> (String, &'static str) {
    if bytes.starts_with(&[0xEF, 0xBB, 0xBF]) {
        return (
            String::from_utf8_lossy(&bytes[3..]).into_owned(),
            "UTF-8",
        );
    }
    if bytes.starts_with(&[0xFF, 0xFE]) {
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        return (String::from_utf16_lossy(&units), "UTF-16 LE");
    }
    if bytes.starts_with(&[0xFE, 0xFF]) {
        let units: Vec<u16> = bytes[2..]
            .chunks_exact(2)
            .map(|c| u16::from_be_bytes([c[0], c[1]]))
            .collect();
        return (String::from_utf16_lossy(&units), "UTF-16 BE");
    }
    (String::from_utf8_lossy(bytes).into_owned(), "UTF-8")
}

/// Heuristic used only after magic-byte detection has failed to identify a binary format.
pub fn is_probably_text(bytes: &[u8]) -> bool {
    if bytes.is_empty() {
        return true;
    }
    if bytes.starts_with(&[0xFF, 0xFE]) || bytes.starts_with(&[0xFE, 0xFF]) {
        return true;
    }
    let sample = &bytes[..bytes.len().min(8192)];
    if sample.contains(&0) {
        return false;
    }
    let control = sample
        .iter()
        .filter(|b| **b < 0x09 || (**b > 0x0D && **b < 0x20))
        .count();
    control * 100 / sample.len() <= 2
}

/// Read a whole text file with a hard size limit. Used for TXT, Markdown, CSV, and HTML prep.
pub fn read_text_file(path: &Path) -> CoreResult<(String, &'static str)> {
    let meta = fs::metadata(path).map_err(|e| CoreError::io("Cannot read file", e))?;
    if meta.len() > MAX_TEXT_BYTES {
        return Err(CoreError::new(
            "FILE_TOO_LARGE",
            format!(
                "Text file is {} MiB; the limit for text conversion is {} MiB.",
                meta.len() / (1024 * 1024),
                MAX_TEXT_BYTES / (1024 * 1024)
            ),
        ));
    }
    let mut bytes = Vec::with_capacity(meta.len() as usize);
    fs::File::open(path)
        .and_then(|mut f| f.read_to_end(&mut bytes))
        .map_err(|e| CoreError::io("Cannot read file", e))?;
    Ok(decode_text_bytes(&bytes))
}

pub fn html_escape(input: &str) -> String {
    let mut out = String::with_capacity(input.len() + 16);
    for ch in input.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            _ => out.push(ch),
        }
    }
    out
}

/// Derive a friendly title from a file name (strips the last extension).
pub fn title_from_name(name: &str) -> String {
    let base = name
        .rsplit_once('.')
        .map(|(stem, _)| stem)
        .unwrap_or(name);
    let cleaned: String = base
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let trimmed = cleaned.trim();
    if trimmed.is_empty() {
        "Document".into()
    } else {
        trimmed.chars().take(120).collect()
    }
}

/// Minimal RFC 4180-friendly CSV writing used by spreadsheet conversion.
pub fn write_csv_records<I, R>(path: &Path, records: I) -> CoreResult<usize>
where
    I: IntoIterator<Item = R>,
    R: IntoIterator<Item = String>,
{
    let mut writer = csv::WriterBuilder::new()
        .has_headers(false)
        .flexible(true)
        .from_path(path)
        .map_err(|e| CoreError::io("Cannot create CSV", e))?;
    let mut rows = 0usize;
    for record in records {
        let row: Vec<String> = record.into_iter().collect();
        writer
            .write_record(&row)
            .map_err(|e| CoreError::io("Cannot write CSV", e))?;
        rows += 1;
    }
    writer
        .flush()
        .map_err(|e| CoreError::io("Cannot finalize CSV", e))?;
    Ok(rows)
}
