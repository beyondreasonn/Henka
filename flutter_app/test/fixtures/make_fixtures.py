#!/usr/bin/env python3
"""Regenerate the small offline fixtures used by Henka's Flutter/Host tests.

Requires Pillow and ffmpeg. Run from any directory:
    python3 test/fixtures/make_fixtures.py
"""
from __future__ import annotations
import io, os, shutil, struct, subprocess, sys, tarfile, tempfile, zipfile
from pathlib import Path
from PIL import Image, ImageDraw

OUT = Path(__file__).resolve().parent

def img_base(w=48, h=32):
    img = Image.new("RGBA", (w, h))
    px = img.load()
    for y in range(h):
        for x in range(w):
            px[x, y] = ((x * 5) % 256, (y * 7) % 256, ((x + y) * 3) % 256, 255 if (x + y) % 5 else 110)
    d = ImageDraw.Draw(img)
    d.rectangle([4, 4, w // 2, h // 2], fill=(240, 60, 50, 255))
    d.text((6, h - 14), "Henka", fill=(255, 255, 255, 255))
    return img

def make_images():
    base = img_base()
    base.save(OUT / "sample.png")
    base.convert("RGB").save(OUT / "sample.jpg", quality=90)
    base.save(OUT / "sample_lossless.webp", lossless=True)
    base.convert("RGB").save(OUT / "sample.webp", quality=85)
    base.convert("RGB").save(OUT / "sample.bmp")
    base.save(OUT / "sample.gif")
    base.convert("RGB").save(OUT / "sample.tiff")
    base.convert("RGB").save(OUT / "sample.ico", sizes=[(32, 32)])
    # Animated GIF: two frames moving a box
    frames = []
    for i in range(3):
        f = Image.new("RGB", (32, 24), (20, 30, 40))
        ImageDraw.Draw(f).rectangle([i * 8, 4, i * 8 + 10, 14], fill=(250, 180, 40))
        frames.append(f)
    frames[0].save(OUT / "animated.gif", save_all=True, append_images=frames[1:], duration=120, loop=0)
    # Multi-page TIFF
    p1, p2 = img_base(24, 16), img_base(20, 20)
    p1.save(OUT / "multipage.tiff", save_all=True, append_images=[p2])
    # PDF rendered by Pillow (for detection/unsupported tests)
    base.convert("RGB").save(OUT / "sample.pdf", "PDF", resolution=72.0)
    # HEIC container header only (detection + plan tests; real decoding is Android-only)
    ftyp = bytearray()
    ftyp += (24).to_bytes(4, "big") + b"ftyp" + b"heic" + (0).to_bytes(4, "big") + b"mif1" + b"heic"
    ftyp += (8).to_bytes(4, "big") + b"free"
    (OUT / "header_only.heic").write_bytes(bytes(ftyp))
    (OUT / "empty.png").write_bytes(b"")
    (OUT / "fake.png").write_bytes(b"This is plain text pretending to be a PNG image.\n" * 3)

def make_documents():
    (OUT / "sample.txt").write_text(
        "Henka notes\n===========\n\nA plain text file with <angle brackets> & ampersands.\nSecond line.\n",
        encoding="utf-8",
    )
    (OUT / "sample.md").write_text(
        "# Henka Report\n\n"
        "This is **bold**, *italic*, and `inline code`.\n\n"
        "<script>alert('xss')</script>\n\n"
        "![remote](https://example.invalid/tracker.png)\n\n"
        "[link](https://example.invalid/page)\n\n"
        "- item one\n- item two\n\n"
        "```\ncode block\n```\n",
        encoding="utf-8",
    )
    (OUT / "sample.html").write_text(
        "<!doctype html><html><head><title>Henka</title><link rel=\"stylesheet\" href=\"https://example.invalid/x.css\"></head>"
        "<body><h1>Hello</h1><p>Self-contained test page.</p><img src=\"https://example.invalid/tracker.png\" alt=\"remote\"></body></html>\n",
        encoding="utf-8",
    )
    (OUT / "sample.csv").write_text(
        "name,score,note\nAlice,93,excellent\nBob,78.5,\"likes, commas\"\nCarol,-4,plain text\n",
        encoding="utf-8",
    )
    (OUT / "sample.tsv").write_text("a\tb\n1\t2\n", encoding="utf-8")

def make_xlsx():
    files = {
        "[Content_Types].xml": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/></Types>',
        "_rels/.rels": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>',
        "xl/workbook.xml": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Sheet1" sheetId="1" r:id="rId1"/></sheets></workbook>',
        "xl/_rels/workbook.xml.rels": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>',
        "xl/worksheets/sheet1.xml": '<?xml version="1.0" encoding="UTF-8" standalone="yes"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="inlineStr"><is><t>Name</t></is></c><c r="B1" t="inlineStr"><is><t>Score</t></is></c></row><row r="2"><c r="A2" t="inlineStr"><is><t>Alice</t></is></c><c r="B2"><v>93</v></c></row><row r="3"><c r="A3" t="inlineStr"><is><t>Bob</t></is></c><c r="B3"><v>78.5</v></c></row></sheetData></worksheet>',
    }
    with zipfile.ZipFile(OUT / "sample.xlsx", "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in files.items():
            z.writestr(name, data)
    # Minimal DOCX for "detected but unsupported" honesty tests
    docx = {
        "[Content_Types].xml": '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>',
        "_rels/.rels": '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>',
        "word/document.xml": '<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>Hello Henka</w:t></w:r></w:p></w:body></w:document>',
    }
    with zipfile.ZipFile(OUT / "sample.docx", "w", zipfile.ZIP_DEFLATED) as z:
        for name, data in docx.items():
            z.writestr(name, data)

def make_archives():
    with zipfile.ZipFile(OUT / "sample.zip", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("readme.txt", "Hello from the archive\n")
        z.writestr("folder/notes.md", "# Notes\n\n- one\n- two\n")
        z.writestr("folder/inner/data.csv", "a,b\n1,2\n")
    # Unsafe zip: parent traversal, absolute path, and a safe entry
    with zipfile.ZipFile(OUT / "unsafe.zip", "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("safe.txt", "ok\n")
        z.writestr("../escape.txt", "must never be written\n")
        z.writestr("/absolute.txt", "must never be written\n")
    data = (OUT / "sample.zip").read_bytes()
    (OUT / "truncated.zip").write_bytes(data[: len(data) // 2])
    # Corrupt zip: valid central directory (so detection succeeds) but damaged entry data.
    corrupt = bytearray(data)
    nlen = struct.unpack_from("<H", corrupt, 26)[0]
    elen = struct.unpack_from("<H", corrupt, 28)[0]
    csize = struct.unpack_from("<I", corrupt, 18)[0]
    start = 30 + nlen + elen
    for i in range(start + csize // 3, start + csize // 3 + min(24, max(1, csize // 3))):
        corrupt[i] ^= 0xFF
    (OUT / "corrupt.zip").write_bytes(corrupt)
    with tarfile.open(OUT / "sample.tar", "w") as t:
        for name, text in [("readme.txt", "Hello from tar\n"), ("dir/info.txt", "nested\n")]:
            b = text.encode()
            info = tarfile.TarInfo(name); info.size = len(b)
            t.addfile(info, io.BytesIO(b))
    with tarfile.open(OUT / "sample.tar.gz", "w:gz") as t:
        info1 = tarfile.TarInfo("hello.txt"); payload = b"gzipped hello\n"; info1.size = len(payload)
        t.addfile(info1, io.BytesIO(payload))
    # Password-protected (ZipCrypto) archive for password-handling tests. Requires `zip`.
    if shutil.which("zip"):
        with tempfile.TemporaryDirectory() as td:
            Path(td, "secret.txt").write_text("top secret archive contents\n", encoding="utf-8")
            subprocess.run(
                ["zip", "-q", "-P", "henka-secret", str(OUT / "encrypted.zip"), "secret.txt"],
                cwd=td, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
            )

def run(cmd):
    subprocess.run(cmd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def make_media():
    # 0.8s 440 Hz sine tone in multiple audio containers
    sine = ["-f", "lavfi", "-i", "sine=frequency=440:sample_rate=44100:duration=0.8"]
    run(["ffmpeg", "-y", *sine, "-c:a", "pcm_s16le", str(OUT / "sample.wav")])
    run(["ffmpeg", "-y", *sine, "-c:a", "libmp3lame", "-b:a", "128k", str(OUT / "sample.mp3")])
    run(["ffmpeg", "-y", *sine, "-c:a", "aac", "-b:a", "128k", str(OUT / "sample.m4a")])
    run(["ffmpeg", "-y", *sine, "-c:a", "flac", str(OUT / "sample.flac")])
    run(["ffmpeg", "-y", *sine, "-c:a", "libvorbis", str(OUT / "sample.ogg")])
    run(["ffmpeg", "-y", *sine, "-c:a", "libopus", "-b:a", "96k", str(OUT / "sample.opus")])
    # Tiny video with one video stream and one audio stream
    run(["ffmpeg", "-y", "-f", "lavfi", "-i", "testsrc=size=160x120:rate=10:duration=0.8",
         "-f", "lavfi", "-i", "sine=frequency=330:sample_rate=44100:duration=0.8",
         "-c:v", "mpeg4", "-q:v", "6", "-c:a", "aac", "-b:a", "96k", "-shortest", str(OUT / "sample.mp4")])
    # Tiny video with no audio track (extraction must fail cleanly)
    run(["ffmpeg", "-y", "-f", "lavfi", "-i", "testsrc=size=96x64:rate=8:duration=0.5",
         "-c:v", "mpeg4", "-q:v", "8", "-an", str(OUT / "silent.mp4")])
    run(["ffmpeg", "-y", *sine, "-c:a", "libopus", "-b:a", "96k", str(OUT / "sample.webm")])

if __name__ == "__main__":
    OUT.mkdir(parents=True, exist_ok=True)
    if not shutil.which("ffmpeg"):
        sys.exit("ffmpeg is required to regenerate media fixtures")
    make_images(); make_documents(); make_xlsx(); make_archives(); make_media()
    print("fixtures written:", len(list(OUT.iterdir())), "files")
