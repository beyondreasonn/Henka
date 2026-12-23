# Henka 0.1.0 — Third-party notices

Henka's own source code and bundled original sound cues are licensed as described in `LICENSE`
(Apache-2.0) and `licenses/SOUNDS-LICENSE.md` (CC0-1.0). This file lists the third-party
components included in or linked by the Android application and source tree. Full license texts
are available from each project and are also shown in the app under
**Settings → About Henka → Open-source licenses** (Flutter's `LICENSE` registry plus Henka's
bundled entries).

## Bundled in the Android APK

| Component | Version | License | Project |
|---|---|---|---|
| Flutter engine / `flutter` SDK runtime | 3.50.4 | BSD-3-Clause | https://github.com/flutter/flutter |
| Dart SDK runtime | 3.14.4 | BSD-3-Clause | https://dart.dev |
| `material_ui` Dart package (Material widgets) | 1.1.0 | BSD-3-Clause | https://pub.dev/packages/material_ui |
| `ffi` Dart package | 2.1.4 | BSD-3-Clause | https://pub.dev/packages/ffi |
| FFmpegKit (community rebuild `ffmpeg-kit-full`) | 9.0.2 | LGPL-3.0-or-later | https://github.com/arthenica/ffmpeg-kit |
| FFmpeg libraries (LGPL build; no `--enable-gpl`) | as packaged by FFmpegKit 9.0.2 | LGPL-3.0-or-later (some components LGPL-2.1-or-later / BSD / MIT) | https://ffmpeg.org |
| AndroidX Core KTX | 1.16.0 | Apache-2.0 | https://developer.android.com/jetpack/androidx |
| AndroidX DocumentFile | 1.0.1 | Apache-2.0 | https://developer.android.com/jetpack/androidx |
| Kotlinx Coroutines Android | 1.10.2 | Apache-2.0 | https://github.com/Kotlin/kotlinx.coroutines |

Notes on FFmpegKit/FFmpeg:

- Henka links FFmpegKit as an unmodified library dependency; FFmpegKit and FFmpeg are licensed
  under the GNU Lesser General Public License v3 (LGPLv3). LGPL requires that users be able to
  relink the application against a modified version of the library. Henka does not bundle a
  custom FFmpegKit binary; the standard public Maven artifact is used, and the Flutter/Dart AOT
  code remains dynamically linked through the JNI boundary.
- FFmpegKit 9.0.2 release sources and build scripts: <https://github.com/arthenica/ffmpeg-kit/releases/tag/v9.0.2>.
  FFmpeg sources: <https://ffmpeg.org/download.html>.
- The FFmpeg build packaged in `io.github.maitrungduc1410:ffmpeg-kit-full:9.0.2` is an LGPL
  configuration (no GPL-only codecs such as x264/x265 are bundled). Henka uses the LGPL
  codecs and muxers from that build for audio/video and lossy WebP conversion.

## Bundled in the source tree or build tooling (not shipped as app code)

| Component | License | Use |
|---|---|---|
| Rust standard library and Cargo crates in `rust/Cargo.lock` | MIT / Apache-2.0 (unless noted in crate metadata) | `henka-core`, `henka-jni`, `henka-cli`, `henka-server` |
| `serde` / `serde_json` (Rust) | MIT / Apache-2.0 | JSON envelopes, persistence and `henka-server` |
| `image`, `gif`, `kamadak-exif`, `zip`, `sevenz-rust2`, `tar`, `flate2` (Rust) | MIT / Apache-2.0 / Zlib (per crate) | Pure-Rust image, EXIF, archive and TLS-free compression handling |
| `pulldown-cmark`, `calamine`, `rust_xlsxwriter`, `csv` (Rust) | MIT / Apache-2.0 (per crate) | Markdown/HTML, XLSX/XLS/CSV document conversions |
| `jni`, `tempfile` (Rust) | MIT / Apache-2.0 | Android JNI exports; test-only temporary files |
| Gradle / Android Gradle Plugin / Kotlin compiler | Apache-2.0 | Build only |
| Python, WeasyPrint, Markdown, Pillow, pypdf used by `scripts/` and report builders | respective OSI licenses | Build and verification tooling only |
| DejaVu fonts (embedded in generated PDF reports) | Bitstream Vera / Public-domain-like permissive license | PDF reports only |

## In-app notices

The in-app license page includes:

- `Henka` (Apache-2.0 summary and link to `LICENSE`).
- `Henka sound cues` (CC0-1.0 dedication, generator and manifest).
- `FFmpegKit`, `FFmpeg`, `FFmpeg libraries` (LGPLv3 notice and source links).
- `Flutter`, `Material UI` (BSD-3-Clause notice).
- Every Dart/Flutter package license automatically collected by Flutter's `NOTICES` mechanism
  (`ffi`, `material_ui`, Flutter framework, etc.).

## License text locations

- Apache License 2.0: `LICENSE` in this repository.
- CC0 1.0: <https://creativecommons.org/publicdomain/zero/1.0/legalcode> and
  `licenses/SOUNDS-LICENSE.md`.
- LGPLv3: <https://www.gnu.org/licenses/lgpl-3.0.html>; LGPLv2.1:
  <https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html>.
- BSD-3-Clause: <https://opensource.org/license/bsd-3-clause>.
- Flutter's collected package notices: generated at build time into
  `flutter_assets/NOTICES.Z` and displayed by `showLicensePage` in the app.

If you redistribute a modified build, keep this file, `LICENSE`, `licenses/SOUNDS-LICENSE.md`,
and the in-app notices intact.
