use crate::error::{CoreError, CoreResult};
use crate::formats;
use crate::model::{ArchiveEntryInfo, ArchiveListing, ConvertRequest};
use crate::safe_path::{commit_temp, relative_from_safe, safe_archive_path};
use crate::ModuleOutcome;
use flate2::read::GzDecoder;
use flate2::write::GzEncoder;
use flate2::Compression;
use serde_json::json;
use sevenz_rust2::{ArchiveReader, Password};
use std::fs::{self, File};
use std::io::{self, Read, Write};
use std::path::{Path, PathBuf};

pub const MAX_ENTRIES: usize = 20_000;
pub const MAX_TOTAL_UNCOMPRESSED: u64 = 2 * 1024 * 1024 * 1024;
pub const MAX_SINGLE_ENTRY: u64 = 1024 * 1024 * 1024;
const MAX_ZIP_RATIO: u64 = 250;
const ZIP_RATIO_GRACE: u64 = 256 * 1024 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EntryKind {
    File,
    Dir,
    Symlink,
    Other,
}

#[derive(Debug, Clone)]
pub struct EntryMeta {
    pub name: String,
    pub kind: EntryKind,
    pub declared_size: Option<u64>,
    pub compressed_size: Option<u64>,
    pub encrypted: bool,
}

type Sink<'a> = &'a mut dyn FnMut(&EntryMeta, &mut dyn Read) -> CoreResult<()>;

fn archive_error(context: &str, error: impl std::fmt::Display) -> CoreError {
    CoreError::new("ARCHIVE_ERROR", format!("{context}: {error}"))
}

fn zip_error(context: &str, error: impl std::fmt::Display, encrypted: bool) -> CoreError {
    if encrypted {
        CoreError::new(
            "ARCHIVE_ERROR",
            format!("{context}: {error}. The password may be wrong, or the ZIP encryption method is unsupported."),
        )
    } else {
        archive_error(context, error)
    }
}

fn read_zip(path: &Path, password: Option<&str>, sink: Sink<'_>) -> CoreResult<()> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot open ZIP archive", e))?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| archive_error("Cannot read ZIP archive", e))?;
    let len = archive.len();
    if len > MAX_ENTRIES {
        return Err(CoreError::new(
            "QUOTA_EXCEEDED",
            format!("ZIP archive contains {len} entries; Henka's limit is {MAX_ENTRIES} entries."),
        ));
    }
    for i in 0..len {
        let (name, kind, declared, compressed, encrypted, is_dir) = {
            let raw = archive
                .by_index_raw(i)
                .map_err(|e| archive_error("Cannot read ZIP directory", e))?;
            let name = raw.name().map(|n| n.into_owned()).unwrap_or_default();
            let is_dir = raw.is_dir();
            let mode = raw.unix_mode().unwrap_or(0);
            let kind = if is_dir || name.ends_with('/') {
                EntryKind::Dir
            } else if raw.is_symlink() || (mode & 0o170000) == 0o120000 {
                EntryKind::Symlink
            } else if mode != 0 && (mode & 0o170000) != 0 && (mode & 0o170000) != 0o100000 {
                EntryKind::Other
            } else {
                EntryKind::File
            };
            (name, kind, raw.size(), raw.compressed_size(), raw.encrypted(), is_dir)
        };
        let meta = EntryMeta {
            name: name.clone(),
            kind,
            declared_size: Some(declared),
            compressed_size: Some(compressed),
            encrypted,
        };
        if kind != EntryKind::File {
            let mut empty = io::empty();
            sink(&meta, &mut empty)?;
            continue;
        }
        let mut entry = if encrypted {
            let Some(pw) = password.filter(|p| !p.is_empty()) else {
                return Err(CoreError::new(
                    "PASSWORD_REQUIRED",
                    format!("ZIP entry '{name}' is password-protected. Enter the archive password to continue."),
                ));
            };
            archive
                .by_index_decrypt(i, pw.as_bytes())
                .map_err(|e| zip_error("Cannot open encrypted ZIP entry", e, true))?
        } else {
            archive
                .by_index(i)
                .map_err(|e| archive_error("Cannot open ZIP entry", e))?
        };
        let _ = is_dir;
        sink(&meta, &mut entry)?;
    }
    Ok(())
}

fn gzip_entry_name(path: &Path, display_name: &str) -> String {
    let source = if !display_name.is_empty() {
        display_name.to_string()
    } else {
        path.file_name().and_then(|s| s.to_str()).unwrap_or("archive.gz").to_string()
    };
    let lower = source.to_ascii_lowercase();
    if lower.ends_with(".gz") {
        let stem = &source[..source.len() - 3];
        let stem = stem.rsplit('/').next().unwrap_or(stem);
        if stem.is_empty() {
            "extracted-file".to_string()
        } else {
            stem.to_string()
        }
    } else {
        format!("{source}.out")
    }
}

fn read_gz(path: &Path, display_name: &str, sink: Sink<'_>) -> CoreResult<()> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot open GZ archive", e))?;
    let compressed = file.metadata().map(|m| m.len()).ok();
    let mut decoder = GzDecoder::new(file);
    let meta = EntryMeta {
        name: gzip_entry_name(path, display_name),
        kind: EntryKind::File,
        declared_size: None,
        compressed_size: compressed,
        encrypted: false,
    };
    sink(&meta, &mut decoder)?;
    // Drain the remainder so gzip CRC/trailer errors surface even if the sink stopped early.
    let mut tail = [0u8; 8192];
    loop {
        match decoder.read(&mut tail) {
            Ok(0) => break,
            Ok(_) => {}
            Err(e) => return Err(archive_error("GZ stream is corrupt or truncated", e)),
        }
    }
    Ok(())
}

fn read_tar_stream<R: Read>(reader: R, sink: Sink<'_>) -> CoreResult<()> {
    let mut archive = tar::Archive::new(reader);
    let entries = archive.entries().map_err(|e| archive_error("Cannot read TAR archive", e))?;
    let mut count = 0usize;
    for entry in entries {
        count += 1;
        if count > MAX_ENTRIES {
            return Err(CoreError::new(
                "QUOTA_EXCEEDED",
                format!("TAR archive contains more than {MAX_ENTRIES} entries."),
            ));
        }
        let mut entry = entry.map_err(|e| archive_error("Cannot read TAR entry", e))?;
        let header = entry.header();
        let entry_type = header.entry_type();
        let size = entry.size();
        let raw_path = entry
            .path()
            .map(|p| p.to_string_lossy().into_owned())
            .unwrap_or_else(|_| String::new());
        let kind = if entry_type.is_dir() {
            EntryKind::Dir
        } else if entry_type.is_symlink() || entry_type.is_hard_link() {
            EntryKind::Symlink
        } else if entry_type.is_file() || entry_type == tar::EntryType::Continuous {
            EntryKind::File
        } else {
            EntryKind::Other
        };
        let meta = EntryMeta {
            name: raw_path,
            kind,
            declared_size: Some(size),
            compressed_size: None,
            encrypted: false,
        };
        sink(&meta, &mut entry)?;
    }
    Ok(())
}

fn read_tar(path: &Path, sink: Sink<'_>) -> CoreResult<()> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot open TAR archive", e))?;
    read_tar_stream(file, sink)
}

fn read_tgz(path: &Path, sink: Sink<'_>) -> CoreResult<()> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot open TAR.GZ archive", e))?;
    let decoder = GzDecoder::new(file);
    read_tar_stream(decoder, sink)
}

fn read_7z(path: &Path, password: Option<&str>, sink: Sink<'_>) -> CoreResult<()> {
    let password = match password {
        Some(p) if !p.is_empty() => Password::new(p),
        _ => Password::empty(),
    };
    let mut reader = ArchiveReader::open(path, password).map_err(|e| {
        CoreError::new(
            "ARCHIVE_ERROR",
            format!("Cannot open 7z archive: {e}. The archive may be corrupt, encrypted, or use an unsupported codec."),
        )
    })?;
    let entries = &reader.archive().files;
    if entries.len() > MAX_ENTRIES {
        return Err(CoreError::new(
            "QUOTA_EXCEEDED",
            format!("7z archive contains {} entries; Henka's limit is {MAX_ENTRIES}.", entries.len()),
        ));
    }
    if entries.iter().any(|e| e.is_anti_item) {
        return Err(CoreError::unsupported("7z archives containing anti-items (update/deletion records) are not supported."));
    }
    let mut sink_error: Option<CoreError> = None;
    let callback_result = reader.for_each_entries(|entry, data| {
        let kind = if entry.is_directory {
            EntryKind::Dir
        } else {
            EntryKind::File
        };
        let meta = EntryMeta {
            name: entry.name.clone(),
            kind,
            declared_size: Some(entry.size),
            compressed_size: Some(entry.compressed_size),
            encrypted: false,
        };
        match sink(&meta, data) {
            Ok(()) => Ok(true),
            Err(err) => {
                sink_error = Some(err);
                Ok(false)
            }
        }
    });
    if let Some(err) = sink_error {
        return Err(err);
    }
    callback_result.map_err(|e| {
        CoreError::new(
            "ARCHIVE_ERROR",
            format!("Cannot read 7z archive: {e}. The archive may be encrypted (check the password), corrupt, or use an unsupported codec."),
        )
    })
}

fn read_archive(input: &Path, input_format: &str, display_name: &str, password: Option<&str>, sink: Sink<'_>) -> CoreResult<()> {
    match input_format {
        "zip" => read_zip(input, password, sink),
        "tar" => read_tar(input, sink),
        "tgz" => read_tgz(input, sink),
        "gz" => read_gz(input, display_name, sink),
        "7z" => read_7z(input, password, sink),
        other => Err(CoreError::unsupported(format!("Unsupported archive input '{other}'."))),
    }
}

fn copy_limited(
    reader: &mut dyn Read,
    writer: &mut dyn Write,
    limit: u64,
    label: &str,
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<u64> {
    let mut buf = vec![0u8; 64 * 1024];
    let mut total = 0u64;
    let mut tick = 0u32;
    loop {
        if tick % 8 == 0 && cancelled() {
            return Err(CoreError::cancelled());
        }
        tick = tick.wrapping_add(1);
        let n = reader.read(&mut buf).map_err(|e| archive_error(&format!("Cannot read entry '{label}'"), e))?;
        if n == 0 {
            break;
        }
        total = total.saturating_add(n as u64);
        if total > limit {
            return Err(CoreError::new(
                "QUOTA_EXCEEDED",
                format!("Archive entry '{label}' exceeds the remaining size limit ({} MiB per file, {} GiB total).", MAX_SINGLE_ENTRY / (1024 * 1024), MAX_TOTAL_UNCOMPRESSED / (1024 * 1024 * 1024)),
            ));
        }
        writer.write_all(&buf[..n]).map_err(|e| CoreError::io(&format!("Cannot write entry '{label}'"), e))?;
    }
    Ok(total)
}

fn precheck_zip(path: &Path) -> CoreResult<(u64, u64)> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot open ZIP archive", e))?;
    let mut archive = zip::ZipArchive::new(file).map_err(|e| archive_error("Cannot read ZIP archive", e))?;
    let mut declared_total = 0u64;
    let mut compressed_total = 0u64;
    for i in 0..archive.len() {
        let raw = archive.by_index_raw(i).map_err(|e| archive_error("Cannot read ZIP directory", e))?;
        if raw.is_dir() {
            continue;
        }
        let size = raw.size();
        if size > MAX_SINGLE_ENTRY {
            return Err(CoreError::new(
                "QUOTA_EXCEEDED",
                format!("ZIP entry '{}' declares {} MiB, exceeding the {} MiB per-file limit.", raw.name().map(|n| n.into_owned()).unwrap_or_default(), size / (1024 * 1024), MAX_SINGLE_ENTRY / (1024 * 1024)),
            ));
        }
        declared_total = declared_total.saturating_add(size);
        compressed_total = compressed_total.saturating_add(raw.compressed_size());
    }
    if declared_total > MAX_TOTAL_UNCOMPRESSED {
        return Err(CoreError::new(
            "QUOTA_EXCEEDED",
            format!("ZIP archive declares {} GiB uncompressed, exceeding the {} GiB limit.", declared_total / (1024 * 1024 * 1024), MAX_TOTAL_UNCOMPRESSED / (1024 * 1024 * 1024)),
        ));
    }
    let allowed = compressed_total.saturating_mul(MAX_ZIP_RATIO).saturating_add(ZIP_RATIO_GRACE);
    if declared_total > allowed && declared_total > ZIP_RATIO_GRACE {
        return Err(CoreError::new(
            "QUOTA_EXCEEDED",
            format!(
                "ZIP archive has an extreme expansion ratio ({} MiB compressed to {} MiB uncompressed) and was refused as a zip-bomb risk.",
                compressed_total / (1024 * 1024),
                declared_total / (1024 * 1024)
            ),
        ));
    }
    Ok((declared_total, compressed_total))
}

struct ExtractState {
    root: PathBuf,
    warnings: Vec<String>,
    skipped: usize,
    files: usize,
    total_written: u64,
    created_files: Vec<PathBuf>,
}

fn extract_sink<'a>(
    state: &'a mut ExtractState,
    cancelled: &'a dyn Fn() -> bool,
) -> impl FnMut(&EntryMeta, &mut dyn Read) -> CoreResult<()> + 'a {
    move |meta, reader| {
        if cancelled() {
            return Err(CoreError::cancelled());
        }
        let Some(rel) = safe_archive_path(&meta.name) else {
            state.skipped += 1;
            state.warnings.push(format!("Skipped unsafe entry path: '{}'", meta.name.chars().take(200).collect::<String>()));
            return Ok(());
        };
        match meta.kind {
            EntryKind::Symlink => {
                state.skipped += 1;
                state.warnings.push(format!("Skipped symbolic/hard link entry: '{rel}'"));
                return Ok(());
            }
            EntryKind::Other => {
                state.skipped += 1;
                state.warnings.push(format!("Skipped special file entry: '{rel}'"));
                return Ok(());
            }
            EntryKind::Dir => {
                let target = state.root.join(relative_from_safe(&rel));
                fs::create_dir_all(&target).map_err(|e| CoreError::io("Cannot create folder while extracting", e))?;
                return Ok(());
            }
            EntryKind::File => {}
        }
        if state.files >= MAX_ENTRIES {
            return Err(CoreError::new("QUOTA_EXCEEDED", format!("Archive contains more than {MAX_ENTRIES} files.")));
        }
        let target = state.root.join(relative_from_safe(&rel));
        // Defend against pre-existing symlinks or files at the destination (which should not
        // exist in a fresh extraction directory, but may if the caller reused a directory).
        if let Ok(existing) = fs::symlink_metadata(&target) {
            if existing.file_type().is_symlink() || existing.is_file() {
                return Err(CoreError::new(
                    "OUTPUT_EXISTS",
                    format!("Refusing to overwrite existing path while extracting: {rel}"),
                ));
            }
        }
        if let Some(parent) = target.parent() {
            fs::create_dir_all(parent).map_err(|e| CoreError::io("Cannot create folder while extracting", e))?;
        }
        let remaining = MAX_TOTAL_UNCOMPRESSED.saturating_sub(state.total_written);
        let limit = MAX_SINGLE_ENTRY.min(remaining);
        if remaining == 0 {
            return Err(CoreError::new("QUOTA_EXCEEDED", "Archive exceeds the 2 GiB total extraction limit."));
        }
        let mut out = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&target)
            .map_err(|e| CoreError::io(&format!("Cannot create extracted file '{rel}'"), e))?;
        state.created_files.push(target.clone());
        let written = copy_limited(reader, &mut out, limit, &rel, cancelled)?;
        out.flush().map_err(|e| CoreError::io("Cannot flush extracted file", e))?;
        state.total_written = state.total_written.saturating_add(written);
        state.files += 1;
        Ok(())
    }
}

fn extract_archive(
    request: &ConvertRequest,
    progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<ModuleOutcome> {
    let input = formats::normalize_id(&request.input_format);
    let input_path = Path::new(&request.input_path);
    let out_dir = PathBuf::from(&request.output_path);
    if out_dir.exists() {
        let is_empty = out_dir.is_dir()
            && fs::read_dir(&out_dir).map(|mut d| d.next().is_none()).unwrap_or(false);
        if !is_empty {
            return Err(CoreError::new(
                "OUTPUT_EXISTS",
                "The extraction destination must be a new or empty folder.",
            ));
        }
    }
    if input == "zip" {
        progress(8, "Checking archive");
        precheck_zip(input_path)?;
    }
    fs::create_dir_all(&out_dir).map_err(|e| CoreError::io("Cannot create extraction folder", e))?;
    let mut state = ExtractState {
        root: out_dir.clone(),
        warnings: Vec::new(),
        skipped: 0,
        files: 0,
        total_written: 0,
        created_files: Vec::new(),
    };
    let password = request.settings.password.as_deref();
    // Count every entry (including skipped) for the entry quota.
    let mut seen_entries = 0usize;
    let result = {
        let mut sink = extract_sink(&mut state, cancelled);
        let mut counting_sink = |meta: &EntryMeta, reader: &mut dyn Read| -> CoreResult<()> {
            seen_entries += 1;
            if seen_entries > MAX_ENTRIES {
                return Err(CoreError::new("QUOTA_EXCEEDED", format!("Archive contains more than {MAX_ENTRIES} entries.")));
            }
            sink(meta, reader)
        };
        read_archive(input_path, &input, &request.display_name, password, &mut counting_sink)
    };
    if let Err(err) = result {
        // Best-effort cleanup of a partial extraction.
        let _ = fs::remove_dir_all(&out_dir);
        return Err(err);
    }
    progress(92, "Verifying extraction");
    if state.skipped > 0 {
        state.warnings.push(format!("{} unsafe or unsupported entr{} skipped.", state.skipped, if state.skipped == 1 { "y was" } else { "ies were" }));
    }
    state.warnings.push(format!(
        "Extracted {} file(s) ({} bytes). Limits: {} entries, 1 GiB per file, 2 GiB total.",
        state.files, state.total_written, MAX_ENTRIES
    ));
    Ok(ModuleOutcome {
        output_bytes: state.total_written,
        warnings: state.warnings,
        validation: format!("Extracted {} file(s) into a new folder", state.files),
        metadata: json!({
            "files": state.files,
            "skipped": state.skipped,
            "totalBytes": state.total_written,
            "outputDirectory": request.output_path,
        }),
    })
}

fn pack_zip(
    request: &ConvertRequest,
    input_format: &str,
    temp_out: &Path,
    _progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<(u64, Vec<String>, usize)> {
    let input_path = Path::new(&request.input_path);
    let level = request.settings.compression_level.unwrap_or(6).min(9) as i64;
    let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create ZIP output", e))?;
    let mut writer = zip::ZipWriter::new(file);
    let file_opts = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Deflated)
        .compression_level(Some(level))
        .unix_permissions(0o644)
        .large_file(true);
    let dir_opts = zip::write::SimpleFileOptions::default()
        .compression_method(zip::CompressionMethod::Stored)
        .unix_permissions(0o755);
    let mut warnings = Vec::new();
    let mut count = 0usize;
    let mut total = 0u64;
    let password = request.settings.password.as_deref();
    {
        let mut sink = |meta: &EntryMeta, reader: &mut dyn Read| -> CoreResult<()> {
            if cancelled() {
                return Err(CoreError::cancelled());
            }
            let safe = safe_archive_path(&meta.name).ok_or_else(|| {
                CoreError::new(
                    "UNSAFE_ARCHIVE_ENTRY",
                    format!("Archive contains an unsafe entry path '{}'; conversion was refused. Extract it to inspect/copy entries manually instead.", meta.name.chars().take(120).collect::<String>()),
                )
            })?;
            count += 1;
            if count > MAX_ENTRIES {
                return Err(CoreError::new("QUOTA_EXCEEDED", format!("Archive contains more than {MAX_ENTRIES} entries.")));
            }
            match meta.kind {
                EntryKind::Dir => {
                    writer
                        .add_directory(format!("{safe}/"), dir_opts)
                        .map_err(|e| archive_error("Cannot write ZIP folder entry", e))?;
                    Ok(())
                }
                EntryKind::File => {
                    let remaining = MAX_TOTAL_UNCOMPRESSED.saturating_sub(total);
                    if remaining == 0 {
                        return Err(CoreError::new("QUOTA_EXCEEDED", "Archive exceeds the 2 GiB uncompressed limit."));
                    }
                    let limit = MAX_SINGLE_ENTRY.min(remaining);
                    writer
                        .start_file(safe.clone(), file_opts)
                        .map_err(|e| archive_error("Cannot start ZIP entry", e))?;
                    let written = copy_limited(reader, &mut writer, limit, &safe, cancelled)?;
                    total = total.saturating_add(written);
                    Ok(())
                }
                EntryKind::Symlink => Err(CoreError::new(
                    "UNSAFE_ARCHIVE_ENTRY",
                    format!("Archive contains a symbolic link entry ('{safe}'); repackaging it safely is not supported."),
                )),
                EntryKind::Other => Err(CoreError::new(
                    "UNSAFE_ARCHIVE_ENTRY",
                    format!("Archive contains a special file entry ('{safe}'); repackaging it safely is not supported."),
                )),
            }
        };
        read_archive(input_path, input_format, &request.display_name, password, &mut sink)?;
    }
    let file = writer.finish().map_err(|e| archive_error("Cannot finalize ZIP archive", e))?;
    file.sync_all().map_err(|e| CoreError::io("Cannot flush ZIP archive", e))?;
    let _ = &mut warnings;
    Ok((total, warnings, count))
}

struct TarSpooler<'a, W: Write> {
    builder: tar::Builder<W>,
    spool_dir: PathBuf,
    seq: usize,
    total: u64,
    count: usize,
    cancelled: &'a dyn Fn() -> bool,
}

impl<'a, W: Write> TarSpooler<'a, W> {
    fn push(&mut self, meta: &EntryMeta, reader: &mut dyn Read) -> CoreResult<()> {
        if (self.cancelled)() {
            return Err(CoreError::cancelled());
        }
        let safe = safe_archive_path(&meta.name).ok_or_else(|| {
            CoreError::new(
                "UNSAFE_ARCHIVE_ENTRY",
                format!("Archive contains an unsafe entry path '{}'; conversion was refused.", meta.name.chars().take(120).collect::<String>()),
            )
        })?;
        self.count += 1;
        if self.count > MAX_ENTRIES {
            return Err(CoreError::new("QUOTA_EXCEEDED", format!("Archive contains more than {MAX_ENTRIES} entries.")));
        }
        match meta.kind {
            EntryKind::Dir => {
                let mut header = tar::Header::new_gnu();
                header.set_entry_type(tar::EntryType::Directory);
                header.set_size(0);
                header.set_mode(0o755);
                header.set_mtime(0);
                self.builder
                    .append_data(&mut header, format!("{safe}/"), io::empty())
                    .map_err(|e| archive_error("Cannot write TAR folder entry", e))?;
                Ok(())
            }
            EntryKind::File => {
                let remaining = MAX_TOTAL_UNCOMPRESSED.saturating_sub(self.total);
                if remaining == 0 {
                    return Err(CoreError::new("QUOTA_EXCEEDED", "Archive exceeds the 2 GiB uncompressed limit."));
                }
                let limit = MAX_SINGLE_ENTRY.min(remaining);
                let spool = self.spool_dir.join(format!(".henka-spool-{}-{}.tmp", std::process::id(), self.seq));
                self.seq += 1;
                let write_result = (|| -> CoreResult<u64> {
                    let mut file = File::create(&spool).map_err(|e| CoreError::io("Cannot create temporary spool file", e))?;
                    let written = copy_limited(reader, &mut file, limit, &safe, self.cancelled)?;
                    file.flush().map_err(|e| CoreError::io("Cannot flush temporary spool file", e))?;
                    Ok(written)
                })();
                let written = match write_result {
                    Ok(w) => w,
                    Err(e) => {
                        let _ = fs::remove_file(&spool);
                        return Err(e);
                    }
                };
                let append_result = (|| -> CoreResult<()> {
                    let mut file = File::open(&spool).map_err(|e| CoreError::io("Cannot reopen temporary spool file", e))?;
                    let mut header = tar::Header::new_gnu();
                    header.set_entry_type(tar::EntryType::Regular);
                    header.set_size(written);
                    header.set_mode(0o644);
                    header.set_mtime(0);
                    self.builder
                        .append_data(&mut header, &safe, &mut file)
                        .map_err(|e| archive_error("Cannot write TAR entry", e))?;
                    Ok(())
                })();
                let _ = fs::remove_file(&spool);
                append_result?;
                self.total = self.total.saturating_add(written);
                Ok(())
            }
            EntryKind::Symlink => Err(CoreError::new(
                "UNSAFE_ARCHIVE_ENTRY",
                format!("Archive contains a symbolic link entry ('{safe}'); repackaging it safely is not supported."),
            )),
            EntryKind::Other => Err(CoreError::new(
                "UNSAFE_ARCHIVE_ENTRY",
                format!("Archive contains a special file entry ('{safe}'); repackaging it safely is not supported."),
            )),
        }
    }
}

fn pack_tar_like(
    request: &ConvertRequest,
    input_format: &str,
    output_format: &str,
    temp_out: &Path,
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<(u64, Vec<String>, usize)> {
    let input_path = Path::new(&request.input_path);
    let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create archive output", e))?;
    let spool_dir = temp_out.parent().unwrap_or_else(|| Path::new(".")).to_path_buf();
    let level = request.settings.compression_level.unwrap_or(6).min(9);
    let password = request.settings.password.as_deref();
    let mut warnings = Vec::new();

    let (total, count) = if output_format == "tgz" {
        let encoder = GzEncoder::new(file, Compression::new(level as u32));
        let mut spooler = TarSpooler {
            builder: tar::Builder::new(encoder),
            spool_dir,
            seq: 0,
            total: 0,
            count: 0,
            cancelled,
        };
        {
            let mut sink = |meta: &EntryMeta, reader: &mut dyn Read| spooler.push(meta, reader);
            read_archive(input_path, input_format, &request.display_name, password, &mut sink)?;
        }
        let total = spooler.total;
        let count = spooler.count;
        let mut builder = spooler.builder;
        builder.finish().map_err(|e| archive_error("Cannot finalize TAR stream", e))?;
        let encoder = builder.into_inner().map_err(|e| archive_error("Cannot finalize TAR stream", e))?;
        let file = encoder.finish().map_err(|e| archive_error("Cannot finalize GZIP stream", e))?;
        file.sync_all().map_err(|e| CoreError::io("Cannot flush TAR.GZ output", e))?;
        (total, count)
    } else {
        let mut spooler = TarSpooler {
            builder: tar::Builder::new(file),
            spool_dir,
            seq: 0,
            total: 0,
            count: 0,
            cancelled,
        };
        {
            let mut sink = |meta: &EntryMeta, reader: &mut dyn Read| spooler.push(meta, reader);
            read_archive(input_path, input_format, &request.display_name, password, &mut sink)?;
        }
        let total = spooler.total;
        let count = spooler.count;
        let mut builder = spooler.builder;
        builder.finish().map_err(|e| archive_error("Cannot finalize TAR archive", e))?;
        let mut file = builder.into_inner().map_err(|e| archive_error("Cannot finalize TAR archive", e))?;
        file.flush().map_err(|e| CoreError::io("Cannot flush TAR output", e))?;
        (total, count)
    };
    warnings.push("Directory and file timestamps are normalized to 0 when writing TAR/TAR.GZ entries.".into());
    Ok((total, warnings, count))
}

fn validate_archive_file(path: &Path, output_format: &str) -> CoreResult<usize> {
    let file = File::open(path).map_err(|e| CoreError::io("Cannot reopen archive output", e))?;
    match output_format {
        "zip" => {
            let mut archive = zip::ZipArchive::new(file)
                .map_err(|e| CoreError::new("VALIDATION_FAILED", format!("Output is not a valid ZIP archive: {e}")))?;
            for i in 0..archive.len() {
                let mut entry = archive
                    .by_index(i)
                    .map_err(|e| CoreError::new("VALIDATION_FAILED", format!("ZIP validation failed: {e}")))?;
                let mut sink = io::sink();
                io::copy(&mut entry, &mut sink)
                    .map_err(|e| CoreError::new("VALIDATION_FAILED", format!("ZIP entry failed CRC validation: {e}")))?;
            }
            Ok(archive.len())
        }
        "tar" => {
            let mut archive = tar::Archive::new(file);
            let mut n = 0usize;
            for entry in archive.entries().map_err(|e| CoreError::new("VALIDATION_FAILED", format!("Output is not a valid TAR archive: {e}")))? {
                let mut entry = entry.map_err(|e| CoreError::new("VALIDATION_FAILED", format!("TAR validation failed: {e}")))?;
                let mut sink = io::sink();
                io::copy(&mut entry, &mut sink).map_err(|e| CoreError::new("VALIDATION_FAILED", format!("TAR entry unreadable: {e}")))?;
                n += 1;
            }
            Ok(n)
        }
        "tgz" => {
            let decoder = GzDecoder::new(file);
            let mut archive = tar::Archive::new(decoder);
            let mut n = 0usize;
            for entry in archive.entries().map_err(|e| CoreError::new("VALIDATION_FAILED", format!("Output is not a valid TAR.GZ archive: {e}")))? {
                let mut entry = entry.map_err(|e| CoreError::new("VALIDATION_FAILED", format!("TAR.GZ validation failed: {e}")))?;
                let mut sink = io::sink();
                io::copy(&mut entry, &mut sink).map_err(|e| CoreError::new("VALIDATION_FAILED", format!("TAR.GZ entry unreadable: {e}")))?;
                n += 1;
            }
            Ok(n)
        }
        other => Err(CoreError::unsupported(format!("No validator for archive output '{other}'."))),
    }
}

/// Convert (repack) or extract an archive. `temp_out` is a sibling temporary path for
/// conversions; for extraction the destination directory is taken from request.output_path and
/// `temp_out` is ignored.
pub fn convert_archive(
    request: &ConvertRequest,
    temp_out: &Path,
    progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<ModuleOutcome> {
    let input = formats::normalize_id(&request.input_format);
    let output = if request.operation.as_deref() == Some("extract") {
        "extract".to_string()
    } else {
        formats::normalize_id(&request.output_format)
    };
    let input_path = Path::new(&request.input_path);
    if !input_path.is_file() {
        return Err(CoreError::new("INPUT_NOT_FOUND", format!("Input file does not exist: {}", request.input_path)));
    }
    if !matches!(input.as_str(), "zip" | "7z" | "tar" | "gz" | "tgz") {
        return Err(CoreError::unsupported(format!("{} is not a supported archive input.", formats::label(&input))));
    }
    if output == "extract" {
        progress(5, "Extracting archive");
        return extract_archive(request, progress, cancelled);
    }
    if !matches!(output.as_str(), "zip" | "tar" | "tgz") {
        return Err(CoreError::unsupported(format!(
            "Archive output '{}' is not supported by the Rust archive engine.",
            formats::label(&output)
        )));
    }
    if input == "zip" {
        progress(6, "Checking archive");
        precheck_zip(input_path)?;
    }
    progress(12, "Repackaging archive");
    let pack_result = if output == "zip" {
        pack_zip(request, &input, temp_out, progress, cancelled)
    } else {
        pack_tar_like(request, &input, &output, temp_out, cancelled)
    };
    let (total, mut warnings, count) = match pack_result {
        Ok(v) => v,
        Err(e) => {
            let _ = fs::remove_file(temp_out);
            return Err(e);
        }
    };
    if cancelled() {
        let _ = fs::remove_file(temp_out);
        return Err(CoreError::cancelled());
    }
    progress(90, "Verifying archive");
    let validated = match validate_archive_file(temp_out, &output) {
        Ok(n) => n as usize,
        Err(e) => {
            let _ = fs::remove_file(temp_out);
            return Err(e);
        }
    };
    if validated != count {
        let _ = fs::remove_file(temp_out);
        return Err(CoreError::new(
            "VALIDATION_FAILED",
            format!("Archive validation found {validated} entries but {count} were expected."),
        ));
    }
    warnings.push(format!("Repackaged {} entries ({} bytes uncompressed) into {}.", count, total, formats::label(&output)));
    let bytes = fs::metadata(temp_out).map(|m| m.len()).unwrap_or(0);
    Ok(ModuleOutcome {
        output_bytes: bytes,
        warnings,
        validation: format!("Output verified as {} archive with {} entries", formats::label(&output), validated),
        metadata: json!({
            "entries": count,
            "uncompressedBytes": total,
        }),
    })
}

/// List archive contents without extracting, capped at `limit` entries for the UI.
pub fn list_archive(path: &Path, display_name: &str, limit: usize) -> CoreResult<ArchiveListing> {
    let detected = crate::detect::detect_file(path, Some(display_name));
    let format = detected.format.clone();
    if !matches!(format.as_str(), "zip" | "7z" | "tar" | "gz" | "tgz") {
        return Err(CoreError::invalid_input(format!(
            "This file is detected as {} and is not a supported archive.",
            detected.label
        )));
    }
    let limit = limit.clamp(1, 2000);
    let mut entries: Vec<ArchiveEntryInfo> = Vec::new();
    let mut truncated = false;
    let mut warnings: Vec<String> = Vec::new();
    let mut total_uncompressed = 0u64;
    let mut entry_count = 0usize;
    let mut hard_cap = 200_000usize;

    match format.as_str() {
        "zip" => {
            let file = File::open(path).map_err(|e| CoreError::io("Cannot open ZIP archive", e))?;
            let mut archive = zip::ZipArchive::new(file).map_err(|e| archive_error("Cannot read ZIP archive", e))?;
            entry_count = archive.len();
            for i in 0..archive.len() {
                let raw = archive.by_index_raw(i).map_err(|e| archive_error("Cannot read ZIP directory", e))?;
                let name = raw.name().map(|n| n.into_owned()).unwrap_or_default();
                let unsafe_path = safe_archive_path(&name).is_none();
                total_uncompressed = total_uncompressed.saturating_add(raw.size());
                if raw.encrypted() {
                    warnings.push("Some entries are password-protected; a password is required to convert or extract them.".into());
                }
                if entries.len() < limit {
                    entries.push(ArchiveEntryInfo {
                        unsafe_path,
                        is_dir: raw.is_dir(),
                        encrypted: raw.encrypted(),
                        size_bytes: raw.size(),
                        compressed_bytes: Some(raw.compressed_size()),
                        path: name,
                    });
                } else {
                    truncated = true;
                }
            }
        }
        "tar" | "tgz" => {
            let file = File::open(path).map_err(|e| CoreError::io("Cannot open TAR archive", e))?;
            let mut count_entries = |name: String, is_dir: bool, size: u64| {
                if entry_count >= hard_cap {
                    truncated = true;
                    return false;
                }
                entry_count += 1;
                total_uncompressed = total_uncompressed.saturating_add(size);
                if entries.len() < limit {
                    entries.push(ArchiveEntryInfo {
                        unsafe_path: safe_archive_path(&name).is_none(),
                        is_dir,
                        encrypted: false,
                        size_bytes: size,
                        compressed_bytes: None,
                        path: name,
                    });
                } else {
                    truncated = true;
                }
                !truncated
            };
            if format == "tar" {
                let mut archive = tar::Archive::new(file);
                for entry in archive.entries().map_err(|e| archive_error("Cannot read TAR archive", e))? {
                    let entry = entry.map_err(|e| archive_error("Cannot read TAR entry", e))?;
                    let name = entry.path().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default();
                    let is_dir = entry.header().entry_type().is_dir();
                    let size = entry.size();
                    if !count_entries(name, is_dir, size) {
                        break;
                    }
                }
            } else {
                let decoder = GzDecoder::new(file);
                let mut archive = tar::Archive::new(decoder);
                for entry in archive.entries().map_err(|e| archive_error("Cannot read TAR.GZ archive", e))? {
                    let entry = entry.map_err(|e| archive_error("Cannot read TAR.GZ entry", e))?;
                    let name = entry.path().map(|p| p.to_string_lossy().into_owned()).unwrap_or_default();
                    let is_dir = entry.header().entry_type().is_dir();
                    let size = entry.size();
                    if !count_entries(name, is_dir, size) {
                        break;
                    }
                }
            }
            if truncated {
                warnings.push(format!("Listing truncated to the first {limit} entries."));
            }
        }
        "gz" => {
            let file = File::open(path).map_err(|e| CoreError::io("Cannot open GZ archive", e))?;
            let compressed = file.metadata().ok().map(|m| m.len());
            let mut decoder = GzDecoder::new(file);
            let mut total = 0u64;
            let mut buf = [0u8; 64 * 1024];
            let mut ok = true;
            loop {
                match decoder.read(&mut buf) {
                    Ok(0) => break,
                    Ok(n) => {
                        total = total.saturating_add(n as u64);
                        if total > MAX_TOTAL_UNCOMPRESSED * 4 {
                            ok = false;
                            break;
                        }
                    }
                    Err(e) => {
                        warnings.push(format!("GZ stream could not be fully verified while listing: {e}"));
                        ok = false;
                        break;
                    }
                }
            }
            entry_count = 1;
            total_uncompressed = total;
            entries.push(ArchiveEntryInfo {
                path: gzip_entry_name(path, display_name),
                size_bytes: total,
                compressed_bytes: compressed,
                is_dir: false,
                encrypted: false,
                unsafe_path: false,
            });
            if !ok {
                warnings.push("The GZ file may be corrupt or unusually large.".into());
            }
        }
        "7z" => {
            let reader = ArchiveReader::open(path, Password::empty()).map_err(|e| {
                CoreError::new(
                    "ARCHIVE_ERROR",
                    format!("Cannot list 7z archive: {e}. The archive header may be encrypted, corrupt, or use an unsupported codec."),
                )
            })?;
            let list = &reader.archive().files;
            entry_count = list.len();
            for e in list {
                total_uncompressed = total_uncompressed.saturating_add(e.size);
                if entries.len() < limit {
                    entries.push(ArchiveEntryInfo {
                        path: e.name.clone(),
                        size_bytes: e.size,
                        compressed_bytes: Some(e.compressed_size),
                        is_dir: e.is_directory,
                        encrypted: false,
                        unsafe_path: safe_archive_path(&e.name).is_none(),
                    });
                } else {
                    truncated = true;
                }
            }
            warnings.push("7z entries are listed from the archive header; encrypted content requires a password at conversion time.".into());
        }
        _ => return Err(CoreError::unsupported("Unsupported archive format.")),
    }

    let any_unsafe = entries.iter().any(|e| e.unsafe_path);
    if any_unsafe {
        warnings.push("The archive contains unsafe entry paths (absolute or '..'). Extraction skips them; conversion refuses the archive.".into());
    }
    Ok(ArchiveListing {
        format,
        entry_count,
        total_uncompressed_bytes: total_uncompressed,
        entries,
        truncated,
        warnings,
    })
}

/// Commit helper for archive outputs: validates the temp file was written and renames it.
pub fn commit_archive_temp(temp: &Path, output: &Path) -> CoreResult<()> {
    commit_temp(temp, output).map_err(|e| {
        if e.kind() == io::ErrorKind::AlreadyExists {
            CoreError::output_exists(output)
        } else {
            CoreError::io("Cannot finalize archive output", e)
        }
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use zip::write::SimpleFileOptions;

    fn dir(tag: &str) -> PathBuf {
        let d = std::env::temp_dir().join(format!("henka-arch-test-{}-{tag}", std::process::id()));
        let _ = fs::remove_dir_all(&d);
        fs::create_dir_all(&d).unwrap();
        d
    }

    fn make_zip(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).unwrap();
        let mut w = zip::ZipWriter::new(file);
        for (name, data) in entries {
            w.start_file(*name, SimpleFileOptions::default()).unwrap();
            w.write_all(data).unwrap();
        }
        w.finish().unwrap();
    }

    fn make_tar(path: &Path, entries: &[(&str, &[u8])]) {
        let file = File::create(path).unwrap();
        let mut b = tar::Builder::new(file);
        for (name, data) in entries {
            let mut header = tar::Header::new_gnu();
            header.set_size(data.len() as u64);
            header.set_mode(0o644);
            b.append_data(&mut header, *name, *data).unwrap();
        }
        b.finish().unwrap();
    }

    fn req(input: &Path, output: &Path, in_fmt: &str, out_fmt: &str, op: Option<&str>) -> ConvertRequest {
        ConvertRequest {
            job_id: "arch-test".into(),
            input_path: input.to_string_lossy().into(),
            output_path: output.to_string_lossy().into(),
            input_format: in_fmt.into(),
            output_format: out_fmt.into(),
            settings: Default::default(),
            display_name: input.file_name().unwrap().to_string_lossy().into(),
            operation: op.map(|s| s.to_string()),
            animated: false,
            pages: 1,
        }
    }

    #[test]
    fn zip_to_tar_to_tgz_roundtrip() {
        let d = dir("roundtrip");
        let zip = d.join("a.zip");
        make_zip(&zip, &[("hello.txt", b"hello"), ("sub/world.txt", b"world")]);
        let noop = |_p: u8, _s: &str| {};
        let never = || false;
        let tar = d.join("a.tar");
        let r = req(&zip, &tar, "zip", "tar", None);
        let out = convert_archive(&r, &tar, &noop, &never).unwrap();
        assert_eq!(out.metadata["entries"], 2);
        let tgz = d.join("a.tgz");
        let r2 = req(&tar, &tgz, "tar", "tgz", None);
        convert_archive(&r2, &tgz, &noop, &never).unwrap();
        let listing = list_archive(&tgz, "a.tgz", 100).unwrap();
        assert_eq!(listing.format, "tgz");
        assert_eq!(listing.entry_count, 2);
        assert!(listing.entries.iter().any(|e| e.path == "hello.txt"));
    }

    #[test]
    fn zip_slip_is_skipped_on_extract_and_rejected_on_repack() {
        let d = dir("slip");
        let zip = d.join("evil.zip");
        make_zip(&zip, &[("../escape.txt", b"evil"), ("ok.txt", b"good")]);
        let noop = |_p: u8, _s: &str| {};
        let never = || false;
        let dest = d.join("out");
        let r = req(&zip, &dest, "zip", "extract", Some("extract"));
        let out = convert_archive(&r, &dest, &noop, &never).unwrap();
        assert_eq!(out.metadata["files"], 1);
        assert_eq!(out.metadata["skipped"], 1);
        assert!(dest.join("ok.txt").exists());
        assert!(!d.join("escape.txt").exists());

        let repack = d.join("repacked.zip");
        let r2 = req(&zip, &repack, "zip", "zip", None);
        let err = convert_archive(&r2, &repack, &noop, &never).unwrap_err();
        assert_eq!(err.code, "UNSAFE_ARCHIVE_ENTRY");
        assert!(!repack.exists());
    }

    #[test]
    fn tar_symlink_is_skipped_on_extract() {
        let d = dir("symlink");
        let tar = d.join("links.tar");
        {
            let file = File::create(&tar).unwrap();
            let mut b = tar::Builder::new(file);
            let mut header = tar::Header::new_gnu();
            header.set_entry_type(tar::EntryType::Symlink);
            header.set_size(0);
            header.set_mode(0o777);
            b.append_link(&mut header, "link", "/etc/passwd").unwrap();
            let mut fh = tar::Header::new_gnu();
            fh.set_size(2);
            fh.set_mode(0o644);
            b.append_data(&mut fh, "ok.txt", &b"hi"[..]).unwrap();
            b.finish().unwrap();
        }
        let dest = d.join("extract");
        let r = req(&tar, &dest, "tar", "extract", Some("extract"));
        let out = convert_archive(&r, &dest, &|_, _| {}, &|| false).unwrap();
        assert_eq!(out.metadata["files"], 1);
        assert_eq!(out.metadata["skipped"], 1);
        assert!(!dest.join("link").exists());
    }

    #[test]
    fn refuses_existing_destination() {
        let d = dir("existing");
        let zip = d.join("a.zip");
        make_zip(&zip, &[("a.txt", b"a")]);
        let dest = d.join("dest");
        fs::create_dir_all(&dest).unwrap();
        fs::write(dest.join("user.txt"), b"keep").unwrap();
        let r = req(&zip, &dest, "zip", "extract", Some("extract"));
        let err = convert_archive(&r, &dest, &|_, _| {}, &|| false).unwrap_err();
        assert_eq!(err.code, "OUTPUT_EXISTS");
        assert!(dest.join("user.txt").exists());
    }

    #[test]
    fn listing_reports_unsafe_paths() {
        let d = dir("listing");
        let zip = d.join("evil.zip");
        make_zip(&zip, &[("/abs.txt", b"a"), ("ok.txt", b"b")]);
        let l = list_archive(&zip, "evil.zip", 50).unwrap();
        assert_eq!(l.entry_count, 2);
        assert!(l.entries.iter().any(|e| e.path == "/abs.txt" && e.unsafe_path));
        assert!(l.entries.iter().any(|e| e.path == "ok.txt" && !e.unsafe_path));
    }

    #[test]
    fn cancellation_cleans_partial_extraction() {
        let d = dir("cancel");
        let zip = d.join("a.zip");
        make_zip(&zip, &[("a.txt", &vec![b'a'; 200_000])]);
        let dest = d.join("dest");
        let r = req(&zip, &dest, "zip", "extract", Some("extract"));
        let err = convert_archive(&r, &dest, &|_, _| {}, &|| true).unwrap_err();
        assert_eq!(err.code, "CANCELLED");
        assert!(!dest.exists());
    }
}
