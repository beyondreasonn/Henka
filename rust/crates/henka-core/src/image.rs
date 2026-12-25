use crate::error::{CoreError, CoreResult};
use crate::formats;
use crate::model::ConvertRequest;
use crate::planner::{self, PlanOptions};
use crate::ModuleOutcome;
use image::codecs::bmp::BmpEncoder;
use image::codecs::gif::{GifEncoder, Repeat};
use image::codecs::ico::{IcoEncoder, IcoFrame};
use image::codecs::jpeg::JpegEncoder;
use image::codecs::png::{CompressionType, FilterType as PngFilterType, PngEncoder};
use image::codecs::tiff::TiffEncoder;
use image::codecs::webp::WebPEncoder;
use image::imageops::{self, FilterType};
use image::{ExtendedColorType, ImageEncoder, ImageReader};
use serde_json::json;
use std::fs::File;
use std::io::{BufReader, Write};
use std::path::Path;

/// Refuse images whose decoded size would exhaust a phone's memory.
pub const MAX_PIXELS: u64 = 80_000_000;

fn parse_hex_color(input: Option<&str>) -> CoreResult<[u8; 3]> {
    let Some(raw) = input else {
        return Ok([255, 255, 255]);
    };
    let s = raw.trim().trim_start_matches('#');
    if s.len() != 6 || !s.chars().all(|c| c.is_ascii_hexdigit()) {
        return Err(CoreError::invalid_input(
            "Background colour must be in #RRGGBB format, for example #FFFFFF.",
        ));
    }
    let r = u8::from_str_radix(&s[0..2], 16).unwrap_or(255);
    let g = u8::from_str_radix(&s[2..4], 16).unwrap_or(255);
    let b = u8::from_str_radix(&s[4..6], 16).unwrap_or(255);
    Ok([r, g, b])
}

fn exif_orientation(path: &Path) -> u32 {
    let Ok(file) = File::open(path) else { return 1 };
    let mut reader = BufReader::new(file);
    let Ok(exif) = exif::Reader::new().read_from_container(&mut reader) else {
        return 1;
    };
    let Some(field) = exif.get_field(exif::Tag::Orientation, exif::In::PRIMARY) else {
        return 1;
    };
    match &field.value {
        exif::Value::Short(v) => v.first().copied().unwrap_or(1) as u32,
        exif::Value::Long(v) => v.first().copied().unwrap_or(1),
        _ => 1,
    }
}

fn apply_orientation(img: image::DynamicImage, orientation: u32) -> image::DynamicImage {
    match orientation {
        2 => img.fliph(),
        3 => img.rotate180(),
        4 => img.flipv(),
        5 => img.rotate90().fliph(),
        6 => img.rotate90(),
        7 => img.rotate90().flipv(),
        8 => img.rotate270(),
        _ => img,
    }
}

/// Downscale into the bounding box if requested. Images are never upscaled.
fn resize_if_needed(mut img: image::DynamicImage, max_w: Option<u32>, max_h: Option<u32>) -> image::DynamicImage {
    let (w, h) = (img.width(), img.height());
    if w == 0 || h == 0 {
        return img;
    }
    let mut scale = 1.0f64;
    if let Some(mw) = max_w {
        if mw > 0 {
            scale = scale.min(mw as f64 / w as f64);
        }
    }
    if let Some(mh) = max_h {
        if mh > 0 {
            scale = scale.min(mh as f64 / h as f64);
        }
    }
    if scale >= 1.0 {
        return img;
    }
    let nw = ((w as f64 * scale).round() as u32).max(1);
    let nh = ((h as f64 * scale).round() as u32).max(1);
    if nw == w && nh == h {
        return img;
    }
    img = image::DynamicImage::ImageRgba8(imageops::resize(
        &img.to_rgba8(),
        nw,
        nh,
        FilterType::Lanczos3,
    ));
    img
}

fn flatten_to_rgb(img: &image::DynamicImage, bg: [u8; 3]) -> image::RgbImage {
    let rgba = img.to_rgba8();
    let (w, h) = rgba.dimensions();
    let mut out = image::RgbImage::new(w, h);
    for (dst, src) in out.pixels_mut().zip(rgba.pixels()) {
        let a = src[3] as u32;
        let inv = 255 - a;
        let blend = |fg: u8, b: u8| -> u8 {
            ((fg as u32 * a + b as u32 * inv + 127) / 255).min(255) as u8
        };
        *dst = image::Rgb([
            blend(src[0], bg[0]),
            blend(src[1], bg[1]),
            blend(src[2], bg[2]),
        ]);
    }
    out
}

/// Wrap a JPEG bitstream in a minimal single-page PDF (DCTDecode image XObject).
fn build_image_pdf(jpeg: &[u8], width: u32, height: u32) -> Vec<u8> {
    // 96 CSS pixels per inch -> 72 PDF points per inch.
    let pw = (width as f64 * 0.75).max(1.0);
    let ph = (height as f64 * 0.75).max(1.0);
    let mut out: Vec<u8> = Vec::with_capacity(jpeg.len() + 1024);
    out.extend_from_slice(b"%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");
    let mut offsets: Vec<usize> = Vec::with_capacity(5);

    offsets.push(out.len());
    out.extend_from_slice(b"1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n");

    offsets.push(out.len());
    out.extend_from_slice(b"2 0 obj\n<< /Type /Pages /Kids [3 0 R] /Count 1 >>\nendobj\n");

    offsets.push(out.len());
    out.extend_from_slice(
        format!(
            "3 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {pw:.2} {ph:.2}] /Resources << /XObject << /Im0 4 0 R >> >> /Contents 5 0 R >>\nendobj\n"
        )
        .as_bytes(),
    );

    offsets.push(out.len());
    out.extend_from_slice(
        format!(
            "4 0 obj\n<< /Type /XObject /Subtype /Image /Width {width} /Height {height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {} >>\nstream\n",
            jpeg.len()
        )
        .as_bytes(),
    );
    out.extend_from_slice(jpeg);
    out.extend_from_slice(b"\nendstream\nendobj\n");

    let content = format!("q\n{pw:.2} 0 0 {ph:.2} 0 0 cm\n/Im0 Do\nQ\n");
    offsets.push(out.len());
    out.extend_from_slice(format!("5 0 obj\n<< /Length {} >>\nstream\n", content.len()).as_bytes());
    out.extend_from_slice(content.as_bytes());
    out.extend_from_slice(b"endstream\nendobj\n");

    let xref_pos = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", offsets.len() + 1).as_bytes());
    for offset in &offsets {
        out.extend_from_slice(format!("{offset:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(
        format!(
            "trailer\n<< /Size {} /Root 1 0 R >>\nstartxref\n{xref_pos}\n%%EOF\n",
            offsets.len() + 1
        )
        .as_bytes(),
    );
    out
}

fn encode(
    img: &image::DynamicImage,
    output_format: &str,
    request: &ConvertRequest,
    temp_out: &Path,
    warnings: &mut Vec<String>,
) -> CoreResult<(u32, u32)> {
    let s = &request.settings;
    let quality = s.quality.unwrap_or(88).clamp(1, 100);
    let mut img = img.clone();
    let mut reported_w = img.width();
    let mut reported_h = img.height();

    match output_format {
        "pdf" => {
            let rgb = flatten_to_rgb(&img, parse_hex_color(s.background.as_deref())?);
            reported_w = rgb.width();
            reported_h = rgb.height();
            let mut jpeg: Vec<u8> = Vec::new();
            JpegEncoder::new_with_quality(&mut jpeg, quality)
                .encode_image(&rgb)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("JPEG encoding for PDF failed: {e}")))?;
            let pdf = build_image_pdf(&jpeg, rgb.width(), rgb.height());
            let mut file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create PDF output", e))?;
            file.write_all(&pdf)
                .and_then(|_| file.flush())
                .map_err(|e| CoreError::io("Cannot write PDF output", e))?;
            warnings.push(format!(
                "Image was placed on a single PDF page as JPEG (quality {quality}); text is not searchable."
            ));
        }
        "jpg" => {
            let rgb = flatten_to_rgb(&img, parse_hex_color(s.background.as_deref())?);
            reported_w = rgb.width();
            reported_h = rgb.height();
            // Encode into memory first, then write the finished JPEG with one buffered write.
            // Letting the encoder write straight to an unbuffered File caused thousands of tiny
            // write syscalls on Android storage; the pixels and quality are identical.
            let mut jpeg: Vec<u8> = Vec::new();
            JpegEncoder::new_with_quality(&mut jpeg, quality.clamp(1, 100))
                .encode_image(&rgb)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("JPEG encoding failed: {e}")))?;
            let mut file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create JPEG output", e))?;
            file.write_all(&jpeg)
                .and_then(|_| file.flush())
                .map_err(|e| CoreError::io("Cannot write JPEG output", e))?;
        }
        "png" => {
            let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create PNG output", e))?;
            let rgba = img.to_rgba8();
            reported_w = rgba.width();
            reported_h = rgba.height();
            PngEncoder::new_with_quality(file, CompressionType::Default, PngFilterType::Adaptive)
                .write_image(rgba.as_raw(), rgba.width(), rgba.height(), ExtendedColorType::Rgba8)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("PNG encoding failed: {e}")))?;
        }
        "webp" => {
            // Only the lossless WebP path is executed by the Rust engine. Lossy still WebP is
            // routed by the planner to FFmpegKit's libwebp encoder.
            if !s.lossless.unwrap_or(false) {
                return Err(CoreError::new(
                    "WRONG_ENGINE",
                    "Lossy WebP must be encoded by the media engine.",
                ));
            }
            let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create WebP output", e))?;
            let encoder = WebPEncoder::new_lossless(file);
            if img.color().has_alpha() {
                let rgba = img.to_rgba8();
                reported_w = rgba.width();
                reported_h = rgba.height();
                encoder
                    .encode(rgba.as_raw(), rgba.width(), rgba.height(), ExtendedColorType::Rgba8)
                    .map_err(|e| CoreError::new("ENCODE_FAILED", format!("WebP encoding failed: {e}")))?;
            } else {
                let rgb = img.to_rgb8();
                reported_w = rgb.width();
                reported_h = rgb.height();
                encoder
                    .encode(rgb.as_raw(), rgb.width(), rgb.height(), ExtendedColorType::Rgb8)
                    .map_err(|e| CoreError::new("ENCODE_FAILED", format!("WebP encoding failed: {e}")))?;
            }
        }
        "bmp" => {
            let rgb = flatten_to_rgb(&img, parse_hex_color(s.background.as_deref())?);
            reported_w = rgb.width();
            reported_h = rgb.height();
            let mut file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create BMP output", e))?;
            BmpEncoder::new(&mut file)
                .write_image(rgb.as_raw(), rgb.width(), rgb.height(), ExtendedColorType::Rgb8)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("BMP encoding failed: {e}")))?;
        }
        "gif" => {
            let rgba = img.to_rgba8();
            reported_w = rgba.width();
            reported_h = rgba.height();
            let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create GIF output", e))?;
            let mut encoder = GifEncoder::new(file);
            encoder
                .set_repeat(Repeat::Finite(0))
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("GIF encoding failed: {e}")))?;
            encoder
                .encode_frame(image::Frame::new(rgba))
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("GIF encoding failed: {e}")))?;
            warnings.push("Still GIF output is limited to 256 colours.".into());
        }
        "tiff" => {
            let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create TIFF output", e))?;
            let color = img.color();
            let bytes = if color.has_alpha() {
                std::borrow::Cow::Owned(img.to_rgba8().into_raw())
            } else {
                std::borrow::Cow::Owned(img.to_rgb8().into_raw())
            };
            let ext_color = if color.has_alpha() {
                ExtendedColorType::Rgba8
            } else {
                ExtendedColorType::Rgb8
            };
            TiffEncoder::new(file)
                .write_image(&bytes, img.width(), img.height(), ext_color)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("TIFF encoding failed: {e}")))?;
        }
        "ico" => {
            let rgba = img.to_rgba8();
            let (w, h) = rgba.dimensions();
            let max_side = 256u32;
            let (ico_img, resized) = if w > max_side || h > max_side {
                let scale = (max_side as f64 / w.max(h) as f64).min(1.0);
                let nw = ((w as f64 * scale).round() as u32).clamp(1, 256);
                let nh = ((h as f64 * scale).round() as u32).clamp(1, 256);
                let resized = imageops::resize(&rgba, nw, nh, FilterType::Lanczos3);
                warnings.push(format!("ICO output was downscaled from {w}×{h} to {nw}×{nh} (ICO frames are limited to 256×256 in Henka)."));
                (resized, true)
            } else {
                (rgba, false)
            };
            reported_w = ico_img.width();
            reported_h = ico_img.height();
            let frame = IcoFrame::as_png(ico_img.as_raw(), ico_img.width(), ico_img.height(), ExtendedColorType::Rgba8)
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("ICO frame preparation failed: {e}")))?;
            let file = File::create(temp_out).map_err(|e| CoreError::io("Cannot create ICO output", e))?;
            IcoEncoder::new(file)
                .encode_images(&[frame])
                .map_err(|e| CoreError::new("ENCODE_FAILED", format!("ICO encoding failed: {e}")))?;
            let _ = resized;
        }
        other => {
            return Err(CoreError::unsupported(format!("Image output '{other}' is not implemented.")));
        }
    }
    let _ = &mut img;
    Ok((reported_w, reported_h))
}

/// Decode the largest PNG-compressed frame of an ICO file without the image crate's strict
/// requirement that embedded PNG frames be RGBA. Many valid ICO files (including ones produced
/// by Pillow) store RGB PNG frames; those should convert like any other icon.
fn decode_ico_png_entry(path: &Path) -> Option<image::DynamicImage> {
    let data = std::fs::read(path).ok()?;
    if data.len() < 6
        || u16::from_le_bytes([data[0], data[1]]) != 0
        || u16::from_le_bytes([data[2], data[3]]) != 1
    {
        return None;
    }
    let count = u16::from_le_bytes([data[4], data[5]]) as usize;
    let mut best: Option<(u32, &[u8])> = None;
    for i in 0..count {
        let off = 6 + i * 16;
        if off + 16 > data.len() {
            break;
        }
        let entry = &data[off..off + 16];
        let w = if entry[0] == 0 { 256u32 } else { entry[0] as u32 };
        let h = if entry[1] == 0 { 256u32 } else { entry[1] as u32 };
        let size = u32::from_le_bytes([entry[8], entry[9], entry[10], entry[11]]) as usize;
        let image_off = u32::from_le_bytes([entry[12], entry[13], entry[14], entry[15]]) as usize;
        let Some(end) = image_off.checked_add(size) else { continue };
        if size < 8 || end > data.len() {
            continue;
        }
        let bytes = &data[image_off..end];
        if &bytes[..8] == b"\x89PNG\r\n\x1a\n" {
            let area = w.saturating_mul(h);
            if best.map_or(true, |(best_area, _)| area > best_area) {
                best = Some((area, bytes));
            }
        }
    }
    let (_, png) = best?;
    image::load_from_memory_with_format(png, image::ImageFormat::Png).ok()
}

/// Convert an image with the pure-Rust engine. The caller (lib.rs) supplies a temporary output
/// path and commits it atomically. The planner must have selected `engine == "rust"`.
pub fn convert_image(
    request: &ConvertRequest,
    temp_out: &Path,
    progress: &dyn Fn(u8, &str),
    cancelled: &dyn Fn() -> bool,
) -> CoreResult<ModuleOutcome> {
    let input = formats::normalize_id(&request.input_format);
    let output = formats::normalize_id(&request.output_format);
    if formats::category(&input) != "image" || (formats::category(&output) != "image" && output != "pdf") {
        return Err(CoreError::unsupported("Image engine received a non-image conversion."));
    }
    let opts = PlanOptions {
        animated: request.animated,
        lossless: request.settings.lossless.unwrap_or(false),
        pages: request.pages,
        operation: request.operation.clone(),
    };
    let plan = planner::plan(&input, &output, &opts);
    if !plan.supported {
        return Err(CoreError::unsupported(plan.reason));
    }
    if plan.engine == "platform" {
        return Err(CoreError::new(
            "PLATFORM_DECODE_REQUIRED",
            "HEIC/HEIF input must be decoded by the Android platform ImageDecoder before conversion.",
        ));
    }
    if plan.engine != "rust" {
        return Err(CoreError::new(
            "WRONG_ENGINE",
            format!("{} → {} must be executed by the '{}' engine.", formats::label(&input), formats::label(&output), plan.engine),
        ));
    }
    let input_path = Path::new(&request.input_path);
    if !input_path.is_file() {
        return Err(CoreError::new("INPUT_NOT_FOUND", format!("Input file does not exist: {}", request.input_path)));
    }
    let meta = std::fs::metadata(input_path).map_err(|e| CoreError::io("Cannot inspect input", e))?;
    if meta.len() > 600 * 1024 * 1024 {
        return Err(CoreError::new("FILE_TOO_LARGE", "Image files larger than 600 MiB are not supported on mobile devices."));
    }
    if cancelled() {
        return Err(CoreError::cancelled());
    }
    progress(10, "Inspecting image");

    let mut dim_reader = ImageReader::open(input_path)
        .map_err(|e| CoreError::io("Cannot open image", e))?
        .with_guessed_format()
        .map_err(|e| CoreError::io("Cannot inspect image format", e))?;
    dim_reader.limits(image::Limits::default());
    let (w, h) = dim_reader
        .into_dimensions()
        .map_err(|e| CoreError::new("DECODE_FAILED", format!("Cannot read image dimensions: {e}")))?;
    if w == 0 || h == 0 {
        return Err(CoreError::new("DECODE_FAILED", "Image has zero width or height."));
    }
    if (w as u64).saturating_mul(h as u64) > MAX_PIXELS {
        return Err(CoreError::new(
            "IMAGE_TOO_LARGE",
            format!("Image is {w}×{h} pixels; Henka's limit is {MAX_PIXELS} pixels to protect device memory."),
        ));
    }
    if cancelled() {
        return Err(CoreError::cancelled());
    }
    progress(25, "Decoding image");

    let mut warnings: Vec<String> = Vec::new();
    let mut reader = ImageReader::open(input_path)
        .map_err(|e| CoreError::io("Cannot open image", e))?
        .with_guessed_format()
        .map_err(|e| CoreError::io("Cannot inspect image format", e))?;
    reader.limits(image::Limits::default());
    let mut img = match reader.decode() {
        Ok(img) => img,
        Err(err) => {
            // ICO files with RGB-compressed PNG frames are valid but rejected by the image
            // crate's ICO decoder. Fall back to decoding those frames directly.
            let fallback = if input == "ico" { decode_ico_png_entry(input_path) } else { None };
            match fallback {
                Some(img) => {
                    warnings.push("ICO frame was decoded from an RGB PNG entry.".into());
                    img
                }
                None => {
                    return Err(CoreError::new(
                        "DECODE_FAILED",
                        format!("The image could not be decoded: {err}"),
                    ))
                }
            }
        }
    };

    let orientation = exif_orientation(input_path);
    if orientation != 1 {
        img = apply_orientation(img, orientation);
        progress(40, "Applying photo orientation");
    }
    img = resize_if_needed(img, request.settings.max_width, request.settings.max_height);

    if cancelled() {
        return Err(CoreError::cancelled());
    }
    progress(55, "Encoding image");
    let (out_w, out_h) = encode(&img, &output, request, temp_out, &mut warnings)?;
    if cancelled() {
        let _ = std::fs::remove_file(temp_out);
        return Err(CoreError::cancelled());
    }
    progress(90, "Verifying output");

    // Validate by reading the produced file back.
    let bytes = std::fs::metadata(temp_out).map(|m| m.len()).unwrap_or(0);
    if bytes == 0 {
        let _ = std::fs::remove_file(temp_out);
        return Err(CoreError::new("VALIDATION_FAILED", "The image encoder produced an empty file."));
    }
    if output == "pdf" {
        let data = std::fs::read(temp_out).unwrap_or_default();
        if !data.starts_with(b"%PDF-1.") || !data.windows(5).any(|w| w == b"%%EOF") {
            let _ = std::fs::remove_file(temp_out);
            return Err(CoreError::new("VALIDATION_FAILED", "The PDF output could not be verified."));
        }
        warnings.push("EXIF metadata (including GPS) was not copied to the output; orientation was baked into the image.".into());
        if input == "gif" {
            warnings.push("Only the first frame of the GIF was placed in the PDF.".into());
        }
        let validation = format!("Output verified as PDF ({bytes} bytes, 1 page)");
        return Ok(ModuleOutcome {
            output_bytes: bytes,
            warnings,
            validation,
            metadata: json!({
                "inputWidth": w,
                "inputHeight": h,
                "outputWidth": out_w,
                "outputHeight": out_h,
                "targetWidth": out_w,
                "targetHeight": out_h,
                "orientationApplied": orientation != 1,
                "quality": request.settings.quality.unwrap_or(88),
                "pages": 1,
            }),
        });
    }
    let verify = ImageReader::open(temp_out)
        .map_err(|e| CoreError::io("Cannot reopen output", e))?
        .with_guessed_format()
        .map_err(|e| CoreError::io("Cannot inspect output format", e))?;
    let (vw, vh) = verify
        .into_dimensions()
        .map_err(|e| CoreError::new("VALIDATION_FAILED", format!("The output image could not be read back: {e}")))?;
    if vw == 0 || vh == 0 {
        let _ = std::fs::remove_file(temp_out);
        return Err(CoreError::new("VALIDATION_FAILED", "The output image has invalid dimensions."));
    }
    warnings.push("EXIF metadata (including GPS) was not copied to the output; orientation was baked into the pixels.".into());
    if input == "gif" && output != "gif" {
        warnings.push("GIF input was treated as a still image (only the first frame was converted).".into());
    }
    let validation = format!("Output verified as {}×{} {}", vw, vh, formats::label(&output));
    Ok(ModuleOutcome {
        output_bytes: bytes,
        warnings,
        validation,
        metadata: json!({
            "inputWidth": w,
            "inputHeight": h,
            "outputWidth": vw,
            "outputHeight": vh,
            "targetWidth": out_w,
            "targetHeight": out_h,
            "orientationApplied": orientation != 1,
            "quality": request.settings.quality.unwrap_or(88),
        }),
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use image::{Rgb, RgbImage};

    fn temp_dir(tag: &str) -> std::path::PathBuf {
        let dir = std::env::temp_dir().join(format!("henka-image-test-{}-{tag}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        dir
    }

    fn sample_png(path: &Path) {
        let mut img = RgbImage::new(32, 16);
        for (x, _y, p) in img.enumerate_pixels_mut() {
            *p = Rgb([(x * 8) as u8, 80, 200]);
        }
        img.save(path).unwrap();
    }

    fn request(dir: &Path, input_format: &str, output_format: &str) -> ConvertRequest {
        ConvertRequest {
            job_id: "img-test".into(),
            input_path: dir.join(format!("in.{input_format}")).to_string_lossy().into(),
            output_path: dir.join(format!("out.{output_format}")).to_string_lossy().into(),
            input_format: input_format.into(),
            output_format: output_format.into(),
            settings: crate::model::Settings::default(),
            display_name: format!("in.{input_format}"),
            operation: None,
            animated: false,
            pages: 1,
        }
    }

    #[test]
    fn png_to_jpg_png_webp_bmp_gif_tiff_ico() {
        let dir = temp_dir("formats");
        sample_png(&dir.join("in.png"));
        let noop = |_p: u8, _s: &str| {};
        let never = || false;
        for fmt in ["jpg", "png", "bmp", "gif", "tiff", "ico"] {
            let mut r = request(&dir, "png", fmt);
            let out = dir.join(format!("out.{fmt}"));
            r.output_path = out.to_string_lossy().into();
            let res = convert_image(&r, &out, &noop, &never).unwrap();
            assert!(res.output_bytes > 0, "empty output for {fmt}");
            let (w, h) = ImageReader::open(&out).unwrap().with_guessed_format().unwrap().into_dimensions().unwrap();
            assert!(w > 0 && h > 0);
        }
        // Lossless webp via Rust engine
        let mut r = request(&dir, "png", "webp");
        r.settings.lossless = Some(true);
        let out = dir.join("out-lossless.webp");
        r.output_path = out.to_string_lossy().into();
        let res = convert_image(&r, &out, &noop, &never).unwrap();
        assert!(res.output_bytes > 0);
    }

    #[test]
    fn resizes_without_upscaling() {
        let dir = temp_dir("resize");
        sample_png(&dir.join("in.png"));
        let mut r = request(&dir, "png", "png");
        r.settings.max_width = Some(16);
        r.settings.max_height = Some(16);
        let out = dir.join("out-resized.png");
        r.output_path = out.to_string_lossy().into();
        let res = convert_image(&r, &out, &|_, _| {}, &|| false).unwrap();
        assert_eq!(res.metadata["outputWidth"], 16);
        assert_eq!(res.metadata["outputHeight"], 8);
        // Asking for a larger box must not upscale.
        let mut r2 = request(&dir, "png", "png");
        r2.input_path = out.to_string_lossy().into();
        r2.settings.max_width = Some(640);
        r2.settings.max_height = Some(640);
        let out2 = dir.join("out-noupscale.png");
        r2.output_path = out2.to_string_lossy().into();
        let res2 = convert_image(&r2, &out2, &|_, _| {}, &|| false).unwrap();
        assert_eq!(res2.metadata["outputWidth"], 16);
    }

    #[test]
    fn converts_ico_with_rgb_png_frame() {
        let dir = temp_dir("ico-rgb");
        let png_path = dir.join("frame.png");
        sample_png(&png_path);
        let png = std::fs::read(&png_path).unwrap();
        // A valid ICO directory pointing at a PNG-compressed RGB frame (not RGBA).
        let mut ico = Vec::new();
        ico.extend_from_slice(&0u16.to_le_bytes());
        ico.extend_from_slice(&1u16.to_le_bytes());
        ico.extend_from_slice(&1u16.to_le_bytes());
        ico.extend_from_slice(&[32, 16, 0, 0]);
        ico.extend_from_slice(&1u16.to_le_bytes());
        ico.extend_from_slice(&32u16.to_le_bytes());
        ico.extend_from_slice(&(png.len() as u32).to_le_bytes());
        ico.extend_from_slice(&22u32.to_le_bytes());
        ico.extend_from_slice(&png);
        let ico_path = dir.join("in.ico");
        std::fs::write(&ico_path, &ico).unwrap();
        let mut r = request(&dir, "ico", "png");
        r.input_path = ico_path.to_string_lossy().into();
        let out = dir.join("out.png");
        r.output_path = out.to_string_lossy().into();
        let res = convert_image(&r, &out, &|_, _| {}, &|| false).unwrap();
        assert_eq!(res.metadata["outputWidth"], 32);
        assert_eq!(res.metadata["outputHeight"], 16);
        assert!(res.warnings.iter().any(|w| w.contains("RGB PNG")));
    }

    #[test]
    fn converts_png_to_single_page_pdf() {
        let dir = temp_dir("pdf");
        sample_png(&dir.join("in.png"));
        let r = request(&dir, "png", "pdf");
        let out = dir.join("out.pdf");
        let res = convert_image(&r, &out, &|_, _| {}, &|| false).unwrap();
        let data = std::fs::read(&out).unwrap();
        assert!(data.starts_with(b"%PDF-1."));
        assert!(data.windows(5).any(|w| w == b"%%EOF"));
        assert!(data.windows(10).any(|w| w == b"/DCTDecode"));
        assert!(res.validation.contains("PDF"));
        assert_eq!(res.metadata["pages"], 1);
        assert!(res.warnings.iter().any(|w| w.contains("PDF") || w.contains("single PDF")));
    }

    #[test]
    fn rejects_lossy_webp_on_rust_engine() {
        let dir = temp_dir("wrong-engine");
        sample_png(&dir.join("in.png"));
        let r = request(&dir, "png", "webp");
        let out = dir.join("out.webp");
        let err = convert_image(&r, &out, &|_, _| {}, &|| false).unwrap_err();
        assert_eq!(err.code, "WRONG_ENGINE");
    }

    #[test]
    fn cancellation_is_honoured() {
        let dir = temp_dir("cancel");
        sample_png(&dir.join("in.png"));
        let r = request(&dir, "png", "png");
        let out = dir.join("out.png");
        let err = convert_image(&r, &out, &|_, _| {}, &|| true).unwrap_err();
        assert_eq!(err.code, "CANCELLED");
        assert!(!out.exists());
    }
}
