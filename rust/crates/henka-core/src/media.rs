use crate::error::{CoreError, CoreResult};
use crate::formats;
use crate::model::{ConvertRequest, Settings};
use crate::planner::{self, PlanOptions};
use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MediaArguments {
    pub args: Vec<String>,
    pub warnings: Vec<String>,
}

fn quality(settings: &Settings, default: u8) -> u8 {
    settings.quality.unwrap_or(default).clamp(1, 100)
}

fn bitrate(settings: &Settings, default_kbps: u32, min: u32, max: u32) -> u32 {
    settings.bitrate_kbps.unwrap_or(default_kbps).clamp(min, max)
}

fn vorbis_q(settings: &Settings) -> String {
    // Map 1-100 quality onto Vorbis -q:a 1-10.
    let q = ((quality(settings, 60) as u32 * 9 + 50) / 100).clamp(1, 10) as f64 / 2.0;
    // Use half-steps between 1.0 and 5.5 for better granularity while staying in the safe range.
    format!("{q:.1}")
}

fn audio_codec_args(output: &str, settings: &Settings, args: &mut Vec<String>) {
    match output {
        "mp3" => {
            let kb = bitrate(settings, 192, 32, 320);
            args.extend(["-c:a".into(), "libmp3lame".into(), "-b:a".into(), format!("{kb}k")]);
        }
        "wav" => args.extend(["-c:a".into(), "pcm_s16le".into()]),
        "flac" => args.extend(["-c:a".into(), "flac".into()]),
        "m4a" => {
            let kb = bitrate(settings, 192, 32, 320);
            args.extend(["-c:a".into(), "aac".into(), "-b:a".into(), format!("{kb}k")]);
        }
        "ogg" => args.extend(["-c:a".into(), "libvorbis".into(), "-q:a".into(), vorbis_q(settings)]),
        "opus" => {
            let kb = bitrate(settings, 128, 16, 510);
            args.extend(["-c:a".into(), "libopus".into(), "-b:a".into(), format!("{kb}k")]);
        }
        other => {
            // Caller validated against the planner, so this is only reachable if planner and
            // argument builder drift apart.
            args.extend(["-c:a".into(), if other == "aac" { "aac" } else { "aac" }.into()]);
        }
    }
}

fn sample_and_channel_args(settings: &Settings, args: &mut Vec<String>) {
    if let Some(sr) = settings.sample_rate {
        if (8_000..=192_000).contains(&sr) {
            args.extend(["-ar".into(), sr.to_string()]);
        }
    }
    if let Some(ch) = settings.channels {
        if (1..=8).contains(&ch) {
            args.extend(["-ac".into(), ch.to_string()]);
        }
    }
}

fn scale_filter(settings: &Settings) -> Option<String> {
    match (settings.width, settings.height) {
        (Some(w), Some(h)) if w > 0 && h > 0 => Some(format!(
            "scale=w='min({w},iw)':h='min({h},ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"
        )),
        (Some(w), _) if w > 0 => Some(format!("scale=w='min({w},iw)':h=-2")),
        (_, Some(h)) if h > 0 => Some(format!("scale=w=-2:h='min({h},ih)'")),
        _ => None,
    }
}

/// Build the FFmpegKit argument vector for a conversion that the planner routed to the media
/// engine. Rust owns this planning so the same arguments are used by the UI, CLI, and tests.
/// FFmpegKit executes the vector without a shell, so filter expressions containing commas and
/// quotes are passed as single arguments exactly as written here.
pub fn media_arguments(request: &ConvertRequest) -> CoreResult<MediaArguments> {
    let input = formats::normalize_id(&request.input_format);
    let output = formats::normalize_id(&request.output_format);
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
    if plan.engine != "media" {
        return Err(CoreError::new(
            "WRONG_ENGINE",
            format!(
                "{} → {} is handled by the '{}' engine, not FFmpegKit.",
                formats::label(&input),
                formats::output_label(&output),
                plan.engine
            ),
        ));
    }
    if !Path::new(&request.input_path).is_file() {
        return Err(CoreError::new(
            "INPUT_NOT_FOUND",
            format!("Input file does not exist: {}", request.input_path),
        ));
    }
    if Path::new(&request.output_path).exists() {
        return Err(CoreError::output_exists(Path::new(&request.output_path)));
    }

    let s = &request.settings;
    let mut args: Vec<String> = vec![
        "-hide_banner".into(),
        "-nostdin".into(),
        "-y".into(),
        "-i".into(),
        request.input_path.clone(),
    ];
    let mut warnings = Vec::new();
    let input_category = formats::category(&input);

    match input_category {
        "image" => {
            if request.animated {
                args.extend(["-map".into(), "0:v:0".into()]);
                if output == "gif" {
                    args.extend(["-c:v".into(), "gif".into(), "-loop".into(), "0".into()]);
                } else {
                    // Animated WebP
                    args.extend(["-c:v".into(), "libwebp_anim".into(), "-loop".into(), "0".into()]);
                    if s.lossless.unwrap_or(false) {
                        args.extend(["-lossless".into(), "1".into()]);
                    } else {
                        args.extend(["-lossless".into(), "0".into(), "-q:v".into(), quality(s, 80).to_string()]);
                    }
                    args.extend(["-compression_level".into(), "4".into()]);
                }
                if output == "webp" {
                    args.extend(["-f".into(), "webp".into()]);
                }
                warnings.push("Animated conversion re-encodes every frame; large or long animations use significant CPU and memory.".into());
            } else {
                args.extend(["-map".into(), "0:v:0".into(), "-frames:v".into(), "1".into()]);
                if output == "webp" {
                    args.extend(["-c:v".into(), "libwebp".into()]);
                    if s.lossless.unwrap_or(false) {
                        args.extend(["-lossless".into(), "1".into()]);
                    } else {
                        args.extend(["-lossless".into(), "0".into(), "-q:v".into(), quality(s, 80).to_string()]);
                    }
                    args.extend(["-compression_level".into(), "4".into(), "-f".into(), "webp".into()]);
                } else {
                    return Err(CoreError::new(
                        "WRONG_ENGINE",
                        "Still images other than lossy WebP are handled by the Rust image engine.",
                    ));
                }
            }
        }
        "audio" => {
            args.extend(["-map".into(), "0:a:0".into(), "-vn".into(), "-sn".into(), "-dn".into()]);
            audio_codec_args(&output, s, &mut args);
            sample_and_channel_args(s, &mut args);
            let fmt = match output.as_str() {
                "m4a" => Some("mp4"),
                "ogg" | "opus" => Some("ogg"),
                "mp3" => Some("mp3"),
                "flac" => Some("flac"),
                "wav" => Some("wav"),
                _ => None,
            };
            if let Some(f) = fmt {
                args.extend(["-f".into(), f.into()]);
            }
            if output == "m4a" {
                args.extend(["-movflags".into(), "+faststart".into()]);
            }
        }
        "video" => {
            if formats::category(&output) == "audio" {
                args.extend(["-map".into(), "0:a:0".into(), "-vn".into(), "-sn".into(), "-dn".into()]);
                audio_codec_args(&output, s, &mut args);
                sample_and_channel_args(s, &mut args);
                let fmt = match output.as_str() {
                    "m4a" => Some("mp4"),
                    "ogg" | "opus" => Some("ogg"),
                    "mp3" => Some("mp3"),
                    "flac" => Some("flac"),
                    "wav" => Some("wav"),
                    _ => None,
                };
                if let Some(f) = fmt {
                    args.extend(["-f".into(), f.into()]);
                }
                if output == "m4a" {
                    args.extend(["-movflags".into(), "+faststart".into()]);
                }
            } else {
                args.extend(["-map".into(), "0:v:0".into(), "-map".into(), "0:a:0?".into(), "-sn".into(), "-dn".into()]);
                let codec_choice = s.video_codec.as_deref().unwrap_or("h264");
                match output.as_str() {
                    "mp4" => {
                        if codec_choice == "mpeg4" {
                            args.extend(["-c:v".into(), "mpeg4".into(), "-q:v".into(), "4".into()]);
                        } else {
                            let kb = bitrate(s, 4_000, 200, 50_000);
                            args.extend([
                                "-c:v".into(),
                                "h264_mediacodec".into(),
                                "-b:v".into(),
                                format!("{kb}k"),
                            ]);
                            warnings.push("MP4 uses the device's hardware H.264 encoder. If the device/FFmpegKit build lacks a working MediaCodec H.264 encoder, retry with the software MPEG-4 codec option.".into());
                        }
                        let kb = bitrate(s, 160, 32, 512);
                        args.extend(["-c:a".into(), "aac".into(), "-b:a".into(), format!("{kb}k")]);
                        args.extend(["-movflags".into(), "+faststart".into(), "-f".into(), "mp4".into()]);
                    }
                    "webm" => {
                        let kb = bitrate(s, 2_000, 100, 50_000);
                        args.extend([
                            "-c:v".into(),
                            "libvpx".into(),
                            "-crf".into(),
                            "12".into(),
                            "-b:v".into(),
                            format!("{kb}k"),
                            "-deadline".into(),
                            "good".into(),
                            "-cpu-used".into(),
                            "4".into(),
                            "-c:a".into(),
                            "libopus".into(),
                            "-b:a".into(),
                            "128k".into(),
                            "-f".into(),
                            "webm".into(),
                        ]);
                        warnings.push("WebM (VP8/Opus) is encoded in software and is slower than MP4.".into());
                    }
                    "mkv" => {
                        if codec_choice == "h264" {
                            let kb = bitrate(s, 4_000, 200, 50_000);
                            args.extend([
                                "-c:v".into(),
                                "h264_mediacodec".into(),
                                "-b:v".into(),
                                format!("{kb}k"),
                            ]);
                        } else {
                            args.extend(["-c:v".into(), "mpeg4".into(), "-q:v".into(), "4".into()]);
                        }
                        if s.audio_codec.as_deref() == Some("opus") {
                            args.extend(["-c:a".into(), "libopus".into(), "-b:a".into(), "128k".into()]);
                        } else {
                            args.extend(["-c:a".into(), "aac".into(), "-b:a".into(), "160k".into()]);
                        }
                        args.extend(["-f".into(), "matroska".into()]);
                    }
                    _ => return Err(CoreError::unsupported("Unsupported video output.")),
                }
                if let Some(filter) = scale_filter(s) {
                    args.extend(["-vf".into(), filter]);
                }
                if let Some(fps) = s.fps {
                    if (1..=240).contains(&fps) {
                        args.extend(["-r".into(), fps.to_string()]);
                    }
                }
                sample_and_channel_args(s, &mut args);
            }
        }
        _ => {
            return Err(CoreError::unsupported(format!(
                "{} → {} is not handled by FFmpegKit.",
                formats::label(&input),
                formats::output_label(&output)
            )));
        }
    }

    args.push(request.output_path.clone());

    // A sanity check: the final argument must be the output path, and no argument may be empty.
    if args.iter().any(|a| a.is_empty()) {
        return Err(CoreError::invalid_input("Internal error: FFmpeg argument list contained an empty value."));
    }
    Ok(MediaArguments { args, warnings })
}

/// Human-readable quoting used only for logs, diagnostics, and tests. Execution must use the
/// argument vector directly, never this string.
pub fn quote_for_display(args: &[String]) -> String {
    args.iter()
        .map(|a| {
            if a.chars().all(|c| c.is_ascii_alphanumeric() || "-_./:+=@".contains(c)) {
                a.clone()
            } else {
                format!("'{}'", a.replace('\'', "'\\''"))
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::model::ConvertRequest;

    fn req(input: &str, output_fmt: &str, settings: Settings) -> ConvertRequest {
        let dir = std::env::temp_dir().join(format!("henka-media-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let input_path = dir.join(format!("in.{input}"));
        if !input_path.exists() {
            std::fs::write(&input_path, b"placeholder").unwrap();
        }
        ConvertRequest {
            job_id: "media-test".into(),
            input_path: input_path.to_string_lossy().into(),
            output_path: dir.join(format!("out-{output_fmt}.{output_fmt}")).to_string_lossy().into(),
            input_format: input.into(),
            output_format: output_fmt.into(),
            settings,
            display_name: format!("in.{input}"),
            operation: None,
            animated: false,
            pages: 1,
        }
    }

    #[test]
    fn builds_mp3_arguments() {
        let r = req("wav", "mp3", Settings { bitrate_kbps: Some(128), ..Default::default() });
        let a = media_arguments(&r).unwrap();
        let joined = a.args.join(" ");
        assert!(joined.contains("-c:a libmp3lame -b:a 128k"));
        assert_eq!(a.args.last().unwrap(), &r.output_path);
    }

    #[test]
    fn builds_mp4_and_scale_filter() {
        let r = req("mov", "mp4", Settings { width: Some(1280), height: Some(720), video_codec: Some("mpeg4".into()), ..Default::default() });
        let a = media_arguments(&r).unwrap();
        let joined = a.args.join(" ");
        assert!(joined.contains("-c:v mpeg4"));
        assert!(joined.contains("-vf scale=w='min(1280,iw)':h='min(720,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"));
        assert!(joined.contains("-map 0:a:0?"));
    }

    #[test]
    fn extracts_audio_from_video() {
        let r = req("mp4", "wav", Settings::default());
        let a = media_arguments(&r).unwrap();
        assert!(a.args.join(" ").contains("-vn"));
        assert!(a.args.join(" ").contains("-c:a pcm_s16le"));
    }

    #[test]
    fn rejects_wrong_engine() {
        let r = req("jpg", "png", Settings::default());
        assert_eq!(media_arguments(&r).unwrap_err().code, "WRONG_ENGINE");
    }

    #[test]
    fn lossy_webp_arguments() {
        let r = req("png", "webp", Settings { quality: Some(85), ..Default::default() });
        let a = media_arguments(&r).unwrap();
        let joined = a.args.join(" ");
        assert!(joined.contains("-c:v libwebp"));
        assert!(joined.contains("-q:v 85"));
        assert!(joined.contains("-frames:v 1"));
        assert!(!joined.contains("lossless 1"));
    }
}
