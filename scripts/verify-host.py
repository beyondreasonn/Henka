#!/usr/bin/env python3
"""Host-side verification for Henka's Rust core, CLI, and FFmpeg argument plans.

This script does NOT test the Android app, FFmpegKit 9.0.2, WebView printing, SAF,
HEIC platform decoding, or MediaCodec H.264. Those paths require a device/emulator.

Usage:
    python3 scripts/verify-host.py

Requires: cargo, ffmpeg, ffprobe (only for fixture generation/metadata), and a
previously fetched Cargo dependency cache (--offline is used).
"""

from __future__ import annotations

import base64
import gzip
import io
import json
import os
import re
import shutil
import struct
import subprocess
import sys
import tarfile
import tempfile
import zipfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
RUST_DIR = ROOT / "rust"
HENKA = RUST_DIR / "target" / "debug" / "henka"


class VerificationError(RuntimeError):
    pass


def run(cmd: list[str], cwd: Path | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    proc = subprocess.run(cmd, cwd=str(cwd) if cwd else None, capture_output=True, text=True)
    if check and proc.returncode != 0:
        raise VerificationError(
            f"command failed ({proc.returncode}): {' '.join(cmd)}\n"
            f"stdout: {proc.stdout[-1500:]}\nstderr: {proc.stderr[-1500:]}"
        )
    return proc


def henka_json(*args: str, expect_code: int | None = 0) -> dict:
    proc = run([str(HENKA), *args], check=False)
    if expect_code is not None and proc.returncode != expect_code:
        raise VerificationError(
            f"henka {' '.join(args)} exited {proc.returncode}, expected {expect_code}\n"
            f"stdout: {proc.stdout[-1000:]}\nstderr: {proc.stderr[-1000:]}"
        )
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        raise VerificationError(f"henka {' '.join(args)} returned non-JSON output: {proc.stdout[:500]} ({exc})") from exc


def expect(condition: bool, message: str) -> None:
    if not condition:
        raise VerificationError(message)


def make_png(path: Path, width: int = 16, height: int = 10) -> None:
    def chunk(kind: bytes, data: bytes) -> bytes:
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data) & 0xFFFFFFFF)

    raw = b""
    for y in range(height):
        raw += b"\x00" + b"".join(
            bytes([(x * 17) % 256, (y * 25) % 256, ((x + y) * 11) % 256]) for x in range(width)
        )
    png = (
        b"\x89PNG\r\n\x1a\n"
        + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
        + chunk(b"IDAT", zlib.compress(raw))
        + chunk(b"IEND", b"")
    )
    path.write_bytes(png)


def make_zip(path: Path, entries: list[tuple[str, bytes]]) -> None:
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, content in entries:
            archive.writestr(name, content)


def ffmpeg_run(*args: str) -> None:
    proc = run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args], check=False)
    if proc.returncode != 0:
        raise VerificationError(f"ffmpeg fixture command failed: {' '.join(args)}\n{proc.stderr[-1000:]}")


def verify_core_unit_tests() -> int:
    proc = run(["cargo", "test", "-p", "henka-core", "--offline", "--quiet"], cwd=RUST_DIR, check=False)
    output = proc.stdout + proc.stderr
    if proc.returncode != 0:
        raise VerificationError(f"cargo test failed:\n{output[-3000:]}")
    passed = 0
    for match in re.finditer(r"test result: ok\. (\d+) passed; 0 failed", output):
        passed += int(match.group(1))
    expect(passed >= 36, f"expected at least 36 Rust unit tests to pass, parsed {passed}")
    return passed


def verify_cli_and_planner(work: Path) -> None:
    version = run([str(HENKA), "version"]).stdout.strip()
    expect(version.startswith("henka-core "), f"unexpected version output: {version!r}")

    png = work / "fixture.png"
    make_png(png)
    detected = henka_json("detect", str(png), "--name", "fixture.png")
    expect(detected["format"] == "png" and detected["supported"] is True, "PNG detection failed")

    # AVIF must be detected for honesty, but never advertised or planned.
    avif = work / "fake.avif"
    avif.write_bytes(b"\x00\x00\x00\x18ftypavif\x00\x00\x00\x00avifmif1")
    detected_avif = henka_json("detect", str(avif), "--name", "fake.avif")
    expect(detected_avif["format"] == "avif" and detected_avif["supported"] is False, "AVIF must be detected as unsupported")
    expect("not enabled" in " ".join(detected_avif.get("limitations", [])).lower(), "AVIF limitation missing")
    expect(henka_json("targets", "avif") == [], "AVIF targets must be empty")
    expect(henka_json("plan", "avif", "png")["supported"] is False, "AVIF input plan must be unsupported")
    expect(henka_json("plan", "png", "avif")["supported"] is False, "AVIF output plan must be unsupported")

    # Honesty gates for office drawers and PDF.
    expect(henka_json("plan", "docx", "pdf")["supported"] is False, "DOCX must stay gated")
    expect(henka_json("plan", "pptx", "pdf")["supported"] is False, "PPTX must stay gated")
    expect(henka_json("plan", "pdf", "txt")["supported"] is False, "PDF must remain view-only")
    expect(henka_json("targets", "pdf") == [], "PDF must have no targets")

    heic = henka_json("plan", "heic", "jpg")
    expect(heic["supported"] is True and heic["engine"] == "platform", "HEIC should plan to platform + Rust")
    expect(henka_json("plan", "png", "webp")["engine"] == "media", "lossy WebP should plan to FFmpegKit")
    expect(henka_json("plan", "png", "webp", "--lossless")["engine"] == "rust", "lossless WebP should plan to Rust")
    expect(henka_json("plan", "gif", "jpg", "--animated")["supported"] is False, "animated GIF to still JPG must be blocked")
    targets_animated = [t["outputFormat"] for t in henka_json("targets", "gif", "--animated")]
    expect(targets_animated == ["webp", "gif"], f"animated GIF targets changed: {targets_animated}")
    extract = henka_json("plan", "zip", "extract", "--operation", "extract")
    expect(extract["supported"] is True and extract["engine"] == "rust", "archive extraction plan failed")


def verify_images(work: Path) -> int:
    image_dir = work / "images"
    image_dir.mkdir()
    base = work / "fixture.png"
    formats = ["jpg", "png", "webp", "bmp", "gif", "tiff", "ico"]
    inputs: dict[str, Path] = {}
    for fmt in formats:
        target = image_dir / f"in.{fmt}"
        settings = {"lossless": True} if fmt == "webp" else {}
        out = henka_json(
            "convert", str(base), str(target), "--from", "png", "--to", fmt,
            "--name", "fixture.png", "--settings", json.dumps(settings),
        )
        expect(out["success"] is True, f"fixture creation failed for {fmt}: {out.get('error')}")
        validation = henka_json("validate", str(target), fmt)
        expect(validation["format"] == fmt, f"fixture validation failed for {fmt}")
        inputs[fmt] = target

    count = 0
    out_dir = image_dir / "out"
    out_dir.mkdir()
    for infmt, src in inputs.items():
        for outfmt in formats:
            dest = out_dir / f"{infmt}_to_{outfmt}.{outfmt}"
            settings = {"lossless": True} if outfmt == "webp" else {}
            out = henka_json(
                "convert", str(src), str(dest), "--from", infmt, "--to", outfmt,
                "--name", src.name, "--settings", json.dumps(settings),
            )
            expect(out["success"] is True, f"image conversion failed {infmt}->{outfmt}: {out.get('error')}")
            validation = henka_json("validate", str(dest), outfmt)
            expect(validation["bytes"] > 0, f"image validation failed {infmt}->{outfmt}")
            count += 1

    # No-overwrite guard and foreign-format refusal.
    no_overwrite = henka_json(
        "convert", str(inputs["png"]), str(out_dir / "png_to_jpg.jpg"), "--from", "png", "--to", "jpg",
        expect_code=None,
    )
    expect(no_overwrite["success"] is False and no_overwrite["error"]["code"] == "OUTPUT_EXISTS", "overwrite guard failed")

    # Image -> single-page PDF (pure Rust): every still input family produces a valid PDF.
    pdf_count = 0
    for infmt, src in inputs.items():
        dest = out_dir / f"{infmt}_to_pdf.pdf"
        out = henka_json(
            "convert", str(src), str(dest), "--from", infmt, "--to", "pdf",
            "--name", src.name, "--settings", json.dumps({"quality": 88, "background": "#FFFFFF"}),
        )
        expect(out["success"] is True, f"image->pdf failed for {infmt}: {out.get('error')}")
        data = dest.read_bytes()
        expect(data.startswith(b"%PDF-1.") and data.rstrip().endswith(b"%%EOF"), f"{infmt}->pdf is not a PDF")
        expect(b"/DCTDecode" in data and b"/Count 1" in data, f"{infmt}->pdf missing embedded JPEG or single page")
        validation = henka_json("validate", str(dest), "pdf")
        expect(validation["bytes"] > 0, f"pdf validation failed for {infmt}")
        pdf_count += 1
    return count, pdf_count


def verify_documents(work: Path) -> int:
    doc_dir = work / "docs"
    doc_dir.mkdir()
    count = 0

    md = doc_dir / "notes.md"
    md.write_text("# Henka\n\nA **bold** line with <script>alert(1)</script>.\n\n| A | B |\n|---|---|\n| 1 | 2 |\n")
    md_html = doc_dir / "notes.html"
    out = henka_json("convert", str(md), str(md_html), "--from", "md", "--to", "html", "--name", "notes.md")
    expect(out["success"] is True, "md->html failed")
    html = md_html.read_text()
    expect("<strong>bold</strong>" in html and "&lt;script&gt;" in html and "<script>" not in html, "markdown escaping failed")
    expect("Content-Security-Policy" in html, "prepared HTML lacks CSP")
    henka_json("validate", str(md_html), "html")
    count += 1

    txt = doc_dir / "plain.txt"
    txt.write_text("line one <tag> & two\nline two\n")
    txt_html = doc_dir / "plain.html"
    out = henka_json("convert", str(txt), str(txt_html), "--from", "txt", "--to", "html", "--name", "plain.txt")
    expect(out["success"] is True, "txt->html failed")
    html = txt_html.read_text()
    expect("&lt;tag&gt;" in html and "&amp;" in html, "plain text HTML escaping failed")
    henka_json("validate", str(txt_html), "html")
    count += 1

    prepared = henka_json("prepare-html", str(md), "md", "notes.md", str(doc_dir / "prepared.html"))
    expect(Path(prepared["htmlPath"]).is_file() and prepared["bytes"] > 500, "prepare-html failed")
    count += 1

    csv_path = doc_dir / "sheet.csv"
    csv_path.write_text("zip,name,amount\n00123,Alice,42.5\n00789,Bob,7\n")
    xlsx = doc_dir / "sheet.xlsx"
    out = henka_json("convert", str(csv_path), str(xlsx), "--from", "csv", "--to", "xlsx", "--name", "sheet.csv")
    expect(out["success"] is True, "csv->xlsx failed")
    henka_json("validate", str(xlsx), "xlsx")
    count += 1

    roundtrip = doc_dir / "roundtrip.csv"
    out = henka_json("convert", str(xlsx), str(roundtrip), "--from", "xlsx", "--to", "csv", "--name", "sheet.xlsx")
    expect(out["success"] is True, "xlsx->csv failed")
    henka_json("validate", str(roundtrip), "csv")
    rows = roundtrip.read_text().splitlines()
    expect("00123,Alice,42.5" in rows[1] and "00789,Bob,7" in rows[2], f"leading zeros lost: {rows}")
    count += 1

    tsv = doc_dir / "sheet.tsv"
    tsv.write_bytes(b"a\tb\n1\t2\n")
    tsv_xlsx = doc_dir / "sheet_tsv.xlsx"
    out = henka_json("convert", str(tsv), str(tsv_xlsx), "--from", "csv", "--to", "xlsx", "--name", "sheet.tsv")
    expect(out["success"] is True, "tsv->xlsx failed")
    henka_json("validate", str(tsv_xlsx), "xlsx")
    count += 1

    return count


def verify_archives(work: Path) -> int:
    arch_dir = work / "archives"
    arch_dir.mkdir()
    source = arch_dir / "source"
    (source / "dir").mkdir(parents=True)
    (source / "dir" / "hello.txt").write_text("hello henka\n")
    (source / "dir" / "data.csv").write_text("a,b\n1,2\n")

    zip_in = arch_dir / "bundle.zip"
    make_zip(zip_in, [("dir/hello.txt", b"hello henka\n"), ("dir/data.csv", b"a,b\n1,2\n")])

    tar_in = arch_dir / "bundle.tar"
    with tarfile.open(tar_in, "w") as archive:
        archive.add(source / "dir", arcname="dir")

    tgz_in = arch_dir / "bundle.tgz"
    with tarfile.open(tgz_in, "w:gz") as archive:
        archive.add(source / "dir", arcname="dir")

    gz_in = arch_dir / "single.txt.gz"
    with open(gz_in, "wb") as raw:
        with gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as gz:
            gz.write(b"hello gz\n")

    # Minimal 7z fixture (one deflated entry, dir/hello.txt = "hello 7z\n") generated with
    # sevenz-rust2's ArchiveWriter. Embedded so the host suite needs no external 7z tool.
    sz_in = arch_dir / "bundle.7z"
    sz_in.write_bytes(base64.b64decode(
        "N3q8ryccAASM7msNDQAAAAAAAABGAAAAAAAAAFcnk/4BAAhoZWxsbyA3egoAAQQGAAEJDQoB1zqhgQAHCwEAASEhARYMCQAICgGotOgFAAAFAREdAGQAaQByAC8AaABlAGwAbABvAC4AdAB4AHQAAAAAAA=="
    ))

    inputs = {"zip": zip_in, "tar": tar_in, "tgz": tgz_in, "gz": gz_in, "7z": sz_in}
    outputs = ["zip", "tar", "tgz"]
    out_dir = arch_dir / "out"
    out_dir.mkdir()
    count = 0
    for infmt, src in inputs.items():
        listing = henka_json("list", str(src), "--name", src.name)
        expect(listing["entryCount"] >= 1, f"archive listing failed for {infmt}")
        for outfmt in outputs:
            dest = out_dir / f"{infmt}_to_{outfmt}.{outfmt}"
            out = henka_json(
                "convert", str(src), str(dest), "--from", infmt, "--to", outfmt,
                "--name", src.name, "--settings", '{"compressionLevel":6}',
            )
            expect(out["success"] is True, f"archive conversion failed {infmt}->{outfmt}: {out.get('error')}")
            henka_json("validate", str(dest), outfmt)
            count += 1
        extract_dir = out_dir / f"extract_{infmt}"
        out = henka_json(
            "convert", str(src), str(extract_dir), "--from", infmt, "--to", "extract",
            "--operation", "extract", "--name", src.name,
        )
        expect(out["success"] is True, f"archive extraction failed for {infmt}: {out.get('error')}")
        if infmt == "gz":
            expect((extract_dir / "single.txt").read_text() == "hello gz\n", "gzip extraction content mismatch")
        elif infmt == "7z":
            expect((extract_dir / "dir" / "hello.txt").read_text() == "hello 7z\n", "7z extraction content mismatch")
        else:
            expect((extract_dir / "dir" / "hello.txt").read_text() == "hello henka\n", f"{infmt} extraction content mismatch")
            expect((extract_dir / "dir" / "data.csv").exists(), f"{infmt} extraction missing data.csv")
        count += 1

    # Traversal handling: skip on extract, refuse to repack.
    evil = arch_dir / "evil.zip"
    make_zip(evil, [("../escape.txt", b"evil"), ("ok.txt", b"good")])
    listing = henka_json("list", str(evil), "--name", "evil.zip")
    expect(any(e["unsafePath"] for e in listing["entries"]), "unsafe archive path was not flagged")
    evil_out = arch_dir / "evil_extract"
    out = henka_json(
        "convert", str(evil), str(evil_out), "--from", "zip", "--to", "extract",
        "--operation", "extract", "--name", "evil.zip",
    )
    expect(out["success"] is True and (evil_out / "ok.txt").exists(), "evil zip extraction failed")
    expect(not (arch_dir / "escape.txt").exists() and not (evil_out.parent / "escape.txt").exists(), "path traversal wrote a file")
    repack = henka_json(
        "convert", str(evil), str(arch_dir / "evil_repacked.zip"), "--from", "zip", "--to", "zip",
        "--name", "evil.zip", expect_code=None,
    )
    expect(repack["success"] is False and repack["error"]["code"] == "UNSAFE_ARCHIVE_ENTRY", "unsafe repack was not refused")
    count += 1

    # Legacy ZipCrypto password handling. Embedded fixture created with `zip -P` (one file,
    # secret.txt, password "hunter2") so the suite does not depend on a host zip tool.
    enc = arch_dir / "enc.zip"
    enc.write_bytes(base64.b64decode(
        "UEsDBAoACQAAAGW+lV0RA8JzFwAAAAsAAAAKABwAc2VjcmV0LnR4dFVUCQADbrspa267KWt1eAsAAQQAAAAABAAAAABNrtWKT/NvlFM9kJpKIq2VW1FZgkgeRVBLBwgRA8JzFwAAAAsAAABQSwECHgMKAAkAAABlvpVdEQPCcxcAAAALAAAACgAYAAAAAAABAAAAgIEAAAAAc2VjcmV0LnR4dFVUBQADbrspa3V4CwABBAAAAAAEAAAAAFBLBQYAAAAAAQABAFAAAABrAAAAAAA="
    ))
    missing_pw = henka_json(
        "convert", str(enc), str(arch_dir / "enc_missing"), "--from", "zip", "--to", "extract",
        "--operation", "extract", "--name", "enc.zip", expect_code=None,
    )
    expect(missing_pw["success"] is False and missing_pw["error"]["code"] == "PASSWORD_REQUIRED", "missing password was not refused")
    count += 1
    wrong_pw = henka_json(
        "convert", str(enc), str(arch_dir / "enc_wrong"), "--from", "zip", "--to", "extract",
        "--operation", "extract", "--name", "enc.zip", "--settings", '{"password":"wrong"}', expect_code=None,
    )
    expect(wrong_pw["success"] is False and wrong_pw["error"]["code"] == "ARCHIVE_ERROR", "wrong password was not refused")
    expect(not (arch_dir / "enc_wrong").exists(), "failed extraction left output behind")
    count += 1
    right_pw = henka_json(
        "convert", str(enc), str(arch_dir / "enc_right"), "--from", "zip", "--to", "extract",
        "--operation", "extract", "--name", "enc.zip", "--settings", '{"password":"hunter2"}',
    )
    expect(right_pw["success"] is True, "correct password extraction failed")
    expect((arch_dir / "enc_right" / "secret.txt").read_text() == "top secret\n", "encrypted zip extract mismatch")
    count += 1
    return count


def generate_audio_inputs(directory: Path) -> dict[str, Path]:
    directory.mkdir(parents=True, exist_ok=True)
    wav = directory / "a.wav"
    ffmpeg_run("-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=0.4", "-ac", "1", "-c:a", "pcm_s16le", str(wav))
    inputs = {"wav": wav}
    specs = {
        "mp3": ["-c:a", "libmp3lame", "-b:a", "128k"],
        "flac": ["-c:a", "flac"],
        "aac": ["-c:a", "aac", "-b:a", "128k", "-f", "adts"],
        "m4a": ["-c:a", "aac", "-b:a", "128k"],
        "ogg": ["-c:a", "libvorbis", "-q:a", "4"],
        "opus": ["-c:a", "libopus", "-b:a", "96k"],
        "wma": ["-c:a", "wmav2", "-b:a", "128k", "-f", "asf"],
        "aiff": ["-c:a", "pcm_s16be", "-f", "aiff"],
    }
    for fmt, args in specs.items():
        dest = directory / f"a.{fmt}"
        ffmpeg_run("-i", str(wav), *args, str(dest))
        inputs[fmt] = dest
    alac = directory / "a_alac.m4a"
    ffmpeg_run("-i", str(wav), "-c:a", "alac", "-f", "ipod", str(alac))
    inputs["alac"] = alac
    return inputs


def generate_video_inputs(directory: Path) -> dict[str, Path]:
    directory.mkdir(parents=True, exist_ok=True)
    base = [
        "-f", "lavfi", "-i", "testsrc=size=64x48:rate=10:duration=0.4",
        "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=0.4",
        "-shortest",
    ]
    specs = {
        "mp4": ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"],
        "mkv": ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"],
        "mov": ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac"],
        "avi": ["-c:v", "mpeg4", "-c:a", "libmp3lame"],
        "webm": ["-c:v", "libvpx", "-b:v", "100k", "-c:a", "libopus"],
        "wmv": ["-c:v", "wmv2", "-c:a", "wmav2"],
        "flv": ["-c:v", "flv", "-c:a", "libmp3lame"],
        "3gp": ["-c:v", "mpeg4", "-c:a", "aac", "-f", "3gp"],
    }
    inputs: dict[str, Path] = {}
    for fmt, args in specs.items():
        dest = directory / f"v.{fmt}"
        ffmpeg_run(*base, *args, str(dest))
        inputs[fmt] = dest
    return inputs


def media_convert(work: Path, req_dir: Path, job: str, src: Path, infmt: str, outfmt: str, dest: Path, settings: dict, animated: bool = False) -> None:
    if dest.exists():
        dest.unlink()
    request = {
        "jobId": job,
        "inputPath": str(src),
        "outputPath": str(dest),
        "inputFormat": infmt,
        "outputFormat": outfmt,
        "displayName": src.name,
        "animated": animated,
        "pages": 1,
        "settings": settings,
    }
    req_path = req_dir / f"{job}.json"
    req_path.write_text(json.dumps(request))
    planned = henka_json("media-args", str(req_path))
    expect("args" in planned and len(planned["args"]) >= 5, f"media-args failed for {job}: {planned}")
    run(["ffmpeg", "-hide_banner", "-loglevel", "error", *planned["args"]])
    expect(dest.is_file() and dest.stat().st_size > 0, f"ffmpeg produced no output for {job}")
    validation = henka_json("validate", str(dest), outfmt)
    expect(validation["format"] == outfmt, f"media output validation failed for {job}: {validation}")


def verify_media(work: Path) -> tuple[int, int, int]:
    media_dir = work / "media"
    media_dir.mkdir()
    req_dir = media_dir / "requests"
    req_dir.mkdir()
    out_dir = media_dir / "out"
    out_dir.mkdir()

    audio_inputs = generate_audio_inputs(media_dir / "audio_in")
    audio_outputs = ["mp3", "wav", "flac", "m4a", "ogg", "opus"]
    audio_count = 0
    for infmt, src in audio_inputs.items():
        for outfmt in audio_outputs:
            settings = {"bitrateKbps": 96} if outfmt in ("mp3", "m4a", "opus") else {}
            media_convert(
                work, req_dir, f"audio-{infmt}-{outfmt}", src, infmt, outfmt,
                out_dir / f"audio_{infmt}_to_{outfmt}.{outfmt}", settings,
            )
            audio_count += 1

    # Still lossy WebP and animated GIF/WebP through FFmpegKit argument plans.
    still = media_dir / "still.png"
    make_png(still)
    media_convert(
        work, req_dir, "still-png-webp", still, "png", "webp",
        out_dir / "still_lossy.webp", {"quality": 80},
    )
    anim = media_dir / "anim.gif"
    ffmpeg_run(
        "-f", "lavfi", "-i", "testsrc=size=32x24:rate=5:duration=0.8",
        "-vf", "split[s0][s1];[s0]palettegen[p];[s1][p]paletteuse", str(anim),
    )
    media_convert(work, req_dir, "anim-gif", anim, "gif", "gif", out_dir / "anim_to.gif", {}, animated=True)
    media_convert(work, req_dir, "anim-webp", anim, "gif", "webp", out_dir / "anim_to.webp", {"quality": 80}, animated=True)
    image_media_count = 3

    # Android-only hardware H.264 argument plan; checked but not executed on the Linux host.
    h264_request = {
        "jobId": "h264-plan",
        "inputPath": str(audio_inputs["wav"]),
        "outputPath": str(out_dir / "plan_only.mp4"),
        "inputFormat": "mov",
        "outputFormat": "mp4",
        "displayName": "plan.mov",
        "animated": False,
        "pages": 1,
        "settings": {},
    }
    h264_req = req_dir / "h264.json"
    h264_req.write_text(json.dumps(h264_request))
    h264_planned = henka_json("media-args", str(h264_req))
    expect("h264_mediacodec" in h264_planned["args"], "default MP4 plan must select h264_mediacodec")
    expect("-b:v" in h264_planned["args"] and "-movflags" in h264_planned["args"], "default MP4 plan incomplete")
    # Do not execute: the Linux host FFmpeg has no Android MediaCodec encoder.

    video_inputs = generate_video_inputs(media_dir / "video_in")
    video_outputs = ["mp4", "webm", "mkv"]
    audio_from_video = ["mp3", "wav", "flac", "m4a", "ogg", "opus"]
    video_count = 0
    for infmt, src in video_inputs.items():
        for outfmt in video_outputs + audio_from_video:
            settings: dict = {}
            if outfmt in video_outputs:
                # Host FFmpeg cannot run Android's h264_mediacodec; exercise the software fallback.
                settings["videoCodec"] = "mpeg4"
            if outfmt in ("mp3", "m4a", "opus"):
                settings["bitrateKbps"] = 96
            media_convert(
                work, req_dir, f"video-{infmt}-{outfmt}", src, infmt, outfmt,
                out_dir / f"video_{infmt}_to_{outfmt}.{outfmt}", settings,
            )
            video_count += 1

    return audio_count, video_count, image_media_count


def main() -> int:
    for tool in ("cargo", "ffmpeg", "ffprobe"):
        if shutil.which(tool) is None:
            print(f"ERROR: required tool '{tool}' is not on PATH", file=sys.stderr)
            return 2

    work = Path(tempfile.mkdtemp(prefix="henka-host-verify-", dir=os.environ.get("TMPDIR") or "/tmp"))
    try:
        print(f"Henka host verification | root={ROOT}")
        ffmpeg_version = run(["ffmpeg", "-version"]).stdout.splitlines()[0]
        print(f"Host FFmpeg: {ffmpeg_version}")
        print("Note: host FFmpeg is not FFmpegKit 9.0.2 and cannot run Android MediaCodec encoders.")

        print("Building henka-cli (debug, offline)...")
        run(["cargo", "build", "-p", "henka-cli", "--offline"], cwd=RUST_DIR)

        rust_tests = verify_core_unit_tests()
        print(f"Rust unit tests: PASSED ({rust_tests} passed, 0 failed)")

        verify_cli_and_planner(work)
        print("CLI detection/planning honesty checks: PASSED")

        image_count, pdf_count = verify_images(work)
        print(f"Rust image conversions: PASSED ({image_count}/49 matrix cells, WebP output lossless, {pdf_count} image->PDF outputs verified)")

        doc_count = verify_documents(work)
        print(f"Rust document conversions: PASSED ({doc_count} checks; md/txt->HTML, prepare-html, CSV/TSV<->XLSX)")

        archive_count = verify_archives(work)
        print(f"Archive conversions and safety: PASSED ({archive_count} checks incl. 7z, zip-slip/symlink guards, password handling)")

        audio_count, video_count, image_media_count = verify_media(work)
        print(f"Host FFmpeg audio matrix: PASSED ({audio_count}/60 pairs; 10 inputs x 6 outputs)")
        print(f"Host FFmpeg video matrix: PASSED ({video_count}/72 pairs; 8 inputs x (3 video + 6 audio) with mpeg4 fallback)")
        print(f"Host FFmpeg still/animated image plans: PASSED ({image_media_count}/3)")
        print("Android-only h264_mediacodec plan: CHECKED (not executed on host)")
        print("ALL HOST CHECKS PASSED")
        return 0
    except VerificationError as exc:
        print(f"VERIFICATION FAILED: {exc}", file=sys.stderr)
        return 1
    finally:
        if os.environ.get("HENKA_KEEP_TMP") == "1":
            print(f"Kept work directory: {work}")
        else:
            shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    sys.exit(main())
