# Henka

**Convert files on your phone. Keep them yours.**

Henka is a private, offline-first file converter for Android. Pick a file, choose a format, convert it on your device, then save or share the result wherever you like. No account, no ads, no paid tier, and no upload unless you explicitly turn on your own self-hosted online server.

## What it does

- **Images** — JPG, PNG, WebP, BMP, GIF, TIFF, ICO; HEIC input; resize long edge; lossless WebP.
- **Audio** — MP3, M4A, WAV, FLAC, OGG, Opus; bitrate control.
- **Video** — MP4, MKV, MOV, WebM, AVI, 3GP and more; resolution presets or audio extraction.
- **Documents** — Markdown, HTML, TXT, CSV, XLSX/XLS; print-friendly PDF output.
- **Archives** — ZIP, 7z, TAR, TGZ and more; extract to a folder or create archives from a selection.

Also included:

- **Presets** — save your favourite quality, size or bitrate options per format for one-tap reuse.
- **Batch** — apply one target and shared options to several files in a queue.
- **Queue controls** — pause, resume, retry, cancel and reorder; interrupted jobs are recovered after a restart.
- **History** — search, filter and sort finished conversions; see before/after sizes and re-save outputs.
- **Material light and dark themes**, with optional original sound cues and haptics that respect silent mode.
- **No network by default.** Online mode is opt-in, HTTPS-only, and points at a server you run yourself.

## Install

Download the latest arm64 release APK from the project's releases page or the delivery link you were given, then open it on the phone and allow installs from that app when prompted. Android 8.0 or newer is required. The current APK is signed with the Android debug key for direct sideloading.

Step-by-step phone instructions, checksum verification and troubleshooting are in [`docs/final/INSTALL.md`](docs/final/INSTALL.md).

## Privacy

Henka stages a file in its private app cache only while converting it, keeps the output until you save, share or clear it, and never sends files anywhere in on-device mode. The app asks for no storage permissions and uses Android's system document picker instead. The optional online mode requires your explicit consent per upload.

## Known limitations

- On-device runtime testing on a physical phone or emulator was not possible in the build environment; see the development report for what is verified.
- PDF is view-only (save, share, open); it is not converted to other formats. DOCX/PPTX and AVIF conversions are disabled.
- Some conversions depend on the Android version and the codecs available on the device.
- The optional online mode requires your own HTTPS server and is not needed for normal use.

## Build from source

Requirements: Flutter 3.50.x, Android SDK 36 / NDK 28, JDK 17, and a Rust toolchain with the `aarch64-linux-android` target.

```bash
# Flutter app (debug)
cd flutter_app && flutter pub get && flutter run

# Android release APK
cd flutter_app && flutter build apk --release --target-platform android-arm64

# Host checks
cargo test --workspace --offline                 # from rust/
python3 scripts/verify-host.py                   # host conversion checks
python3 scripts/generate_sounds.py               # regenerate UI sound cues
```

Repository layout:

```text
flutter_app/   Android app (Dart UI, Kotlin platform host, assets)
rust/          Conversion core, Android JNI facade, CLI and optional online server
scripts/       Build, sound generation and host verification helpers
licenses/      Bundled sound cue license and manifest
docs/final/    Development report, verification, install guide and release guide
```

## License

Henka is licensed under the Apache License 2.0 — see [`LICENSE`](LICENSE). Bundled UI sound cues are original works dedicated to the public domain under CC0 1.0 — see [`licenses/SOUNDS-LICENSE.md`](licenses/SOUNDS-LICENSE.md). Third-party components and their licenses are listed in [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) and in the app under **Settings → About Henka → Open-source licenses**.
