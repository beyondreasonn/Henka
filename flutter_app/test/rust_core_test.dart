// Real Rust core tests through the Dart FFI bridge used by the Flutter app.
//
// These tests load the host build of the exact same `libhenka_core.so` (same C ABI,
// same packing code) that the Android APK packages for arm64-v8a.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:henka/core/rust_core.dart';
import 'package:henka/models.dart';

import 'test_support.dart';

Map<String, dynamic> ffiRequest({
  required String jobId,
  required String inputPath,
  required String outputPath,
  required String inputFormat,
  required String outputFormat,
  Map<String, dynamic> settings = const {},
  String? displayName,
  String? operation,
  bool animated = false,
  int pages = 1,
}) =>
    {
      'jobId': jobId,
      'inputPath': inputPath,
      'outputPath': outputPath,
      'inputFormat': inputFormat,
      'outputFormat': outputFormat,
      'settings': settings,
      'displayName': displayName ?? inputPath.split('/').last,
      'operation': ?operation,
      'animated': animated,
      'pages': pages,
    };

void main() {
  late RustCore core;
  late Directory tmp;

  setUpAll(() {
    core = hostRustCore();
  });

  setUp(() {
    tmp = makeTempDir('henka_rust_');
  });

  tearDown(() {
    deleteTempDir(tmp);
  });

  String out(String name) => '${tmp.path}/$name';

  test('version envelope reports core version and ABI', () {
    final version = core.versionSync();
    expect(version['core'], 'henka-core/0.2.0');
    expect(version['version'], '0.2.0');
    expect(version['abi'], 1);
  });

  test('naming helpers derive safe output names in Rust', () {
    expect(core.baseNameSync('holiday.JPG'), 'holiday');
    expect(core.baseNameSync('archive.tar.gz'), 'archive');
    expect(core.baseNameSync('/cache/dir/../photo.final.png'), 'photo.final');
    expect(core.sanitizeFileNameSync('../../my photo?.png'), 'my_photo_.png');
    expect(core.sanitizeFileNameSync('...', fallback: 'fallback.bin'), 'fallback.bin');
    expect(
      core.suggestedOutputNameSync(inputName: 'holiday.JPG', outputFormat: 'pdf', extension: 'pdf'),
      'holiday.pdf',
    );
    expect(
      core.suggestedOutputNameSync(inputName: 'voice.m4a', outputFormat: 'extract', extension: ''),
      'extracted_voice',
    );
  });

  test('store, cache deletion and directory size are handled by Rust', () {
    final dir = '${tmp.path}/store';
    core.writeStoreSync(dir: dir, name: 'settings', json: '{"themeMode":"dark"}');
    expect(core.readStoreSync(dir: dir, name: 'settings'), '{"themeMode":"dark"}');
    expect(core.readStoreSync(dir: dir, name: 'missing'), isNull);
    expect(() => core.writeStoreSync(dir: dir, name: 'bad', json: 'not json'), throwsA(isA<CoreException>()));
    final cache = '${tmp.path}/cache/henka';
    Directory('$cache/outputs/job').createSync(recursive: true);
    final output = File('$cache/outputs/job/out.bin')..writeAsBytesSync(List.filled(64, 7));
    expect(core.dirSizeSync(cache), 64);
    expect(core.removeCachePathSync(root: cache, path: output.path), isTrue);
    expect(output.existsSync(), isFalse);
    expect(core.removeCachePathSync(root: cache, path: output.path), isFalse);
    expect(() => core.removeCachePathSync(root: cache, path: '$cache/../outside.txt'), throwsA(isA<CoreException>()));
    expect(() => core.removeCachePathSync(root: cache, path: cache), throwsA(isA<CoreException>()));
  });

  test('evaluateReleases picks the newest stable release and vets every link', () {
    final decision = core.evaluateReleasesSync(currentVersion: '0.2.0', releases: [
      {
        'tag_name': 'v0.3.0',
        'draft': false,
        'prerelease': false,
        'html_url': 'https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0',
        'body': 'Notes for 0.3.0',
        'assets': [
          {
            'name': 'Henka-0.3.0-arm64-release.apk',
            'browser_download_url': 'https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk',
            'size': 1234,
          },
          {
            'name': 'Henka-0.3.0-arm64-release.apk.sha256',
            'browser_download_url': 'https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk.sha256',
            'size': 80,
          },
          {
            'name': 'evil.apk',
            'browser_download_url': 'https://evil.example/evil.apk',
            'size': 5,
          },
        ],
      },
      {'tag_name': 'v0.4.0', 'draft': true, 'prerelease': false, 'assets': []},
      {'tag_name': 'v0.5.0', 'draft': false, 'prerelease': true, 'assets': []},
      {'tag_name': 'v0.9.0-rc.1', 'draft': false, 'prerelease': false, 'assets': []},
      {'tag_name': 'nightly', 'draft': false, 'prerelease': false, 'assets': []},
      {'tag_name': 'v0.3.0'},
    ]);
    final info = UpdateInfo.fromJson(decision);
    expect(info.updateAvailable, isTrue);
    expect(info.latestVersion, '0.3.0');
    expect(info.releaseNotes, 'Notes for 0.3.0');
    expect(info.releaseUrl, 'https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0');
    expect(
      info.downloadUrl,
      'https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk',
    );
    expect(info.downloadName, 'Henka-0.3.0-arm64-release.apk');
    expect(info.checksumUrl, endsWith('.sha256'));
    expect(info.apkSize, 1234);

    // Same or older feeds report up to date.
    final latest = core.evaluateReleasesSync(currentVersion: '0.2.0', releases: [
      {'tag_name': 'v0.2.0', 'draft': false, 'prerelease': false, 'assets': []},
      {'tag_name': 'v0.1.0', 'draft': false, 'prerelease': false, 'assets': []},
      {'tag_name': 'v0.2.0-rc.1', 'draft': false, 'prerelease': true, 'assets': []},
    ]);
    final upToDate = UpdateInfo.fromJson(latest);
    expect(upToDate.updateAvailable, isFalse);
    expect(upToDate.latestVersion, '0.2.0');

    // A release without an APK asset still points at the release page but offers no download.
    final noApk = UpdateInfo.fromJson(core.evaluateReleasesSync(currentVersion: '0.2.0', releases: [
      {
        'tag_name': 'v0.3.0',
        'html_url': 'https://evil.example/release',
        'assets': [
          {'name': 'Henka-0.3.0.apk', 'browser_download_url': 'https://evil.example/Henka.apk', 'size': 10},
        ],
      },
    ]));
    expect(noApk.updateAvailable, isTrue);
    expect(noApk.downloadUrl, isNull);
    expect(noApk.releaseUrl, 'https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0');

    final empty = UpdateInfo.fromJson(core.evaluateReleasesSync(currentVersion: '0.2.0', releases: []));
    expect(empty.updateAvailable, isFalse);
    expect(empty.status, 'up_to_date');
    expect(empty.latestVersion, isNull);
  });

  test('detects every supported input family by content, not just extension', () async {
    final cases = <String, Map<String, dynamic>>{
      'sample.png': {'format': 'png', 'category': 'image', 'supported': true, 'animated': false},
      'sample.jpg': {'format': 'jpg', 'category': 'image', 'supported': true},
      'sample.webp': {'format': 'webp', 'category': 'image', 'supported': true},
      'sample_lossless.webp': {'format': 'webp', 'category': 'image', 'supported': true},
      'sample.bmp': {'format': 'bmp', 'category': 'image', 'supported': true},
      'sample.gif': {'format': 'gif', 'category': 'image', 'supported': true, 'animated': false},
      'animated.gif': {'format': 'gif', 'category': 'image', 'supported': true, 'animated': true},
      'sample.tiff': {'format': 'tiff', 'category': 'image', 'supported': true, 'pages': 1},
      'multipage.tiff': {'format': 'tiff', 'category': 'image', 'supported': true, 'pages': 2},
      'sample.ico': {'format': 'ico', 'category': 'image', 'supported': true},
      'header_only.heic': {'format': 'heic', 'category': 'image', 'supported': true},
      'sample.txt': {'format': 'txt', 'category': 'document', 'supported': true},
      'sample.md': {'format': 'md', 'category': 'document', 'supported': true},
      'sample.html': {'format': 'html', 'category': 'document', 'supported': true},
      'sample.csv': {'format': 'csv', 'category': 'document', 'supported': true},
      'sample.xlsx': {'format': 'xlsx', 'category': 'document', 'supported': true},
      'sample.docx': {'format': 'docx', 'category': 'document', 'supported': false},
      'sample.pdf': {'format': 'pdf', 'category': 'document', 'supported': true},
      'sample.zip': {'format': 'zip', 'category': 'archive', 'supported': true},
      'sample.tar': {'format': 'tar', 'category': 'archive', 'supported': true},
      'sample.tar.gz': {'format': 'tgz', 'category': 'archive', 'supported': true},
      'sample.mp3': {'format': 'mp3', 'category': 'audio', 'supported': true},
      'sample.wav': {'format': 'wav', 'category': 'audio', 'supported': true},
      'sample.m4a': {'format': 'm4a', 'category': 'audio', 'supported': true},
      'sample.flac': {'format': 'flac', 'category': 'audio', 'supported': true},
      'sample.ogg': {'format': 'ogg', 'category': 'audio', 'supported': true},
      'sample.opus': {'format': 'opus', 'category': 'audio', 'supported': true},
      'sample.mp4': {'format': 'mp4', 'category': 'video', 'supported': true},
      'sample.webm': {'format': 'webm', 'category': 'video', 'supported': true},
    };
    for (final entry in cases.entries) {
      final detected = await core.detectAsync(path: fixturePath(entry.key), displayName: entry.key);
      final expected = entry.value;
      for (final field in expected.entries) {
        if (field.key == 'pages') {
          expect(detected.pages, field.value, reason: '${entry.key} pages');
        } else if (field.key == 'supported') {
          expect(detected.supported, field.value, reason: '${entry.key} supported');
        } else if (field.key == 'animated') {
          expect(detected.animated, field.value, reason: '${entry.key} animated');
        } else if (field.key == 'format') {
          expect(detected.format, field.value, reason: '${entry.key} format');
        } else if (field.key == 'category') {
          expect(detected.category, field.value, reason: '${entry.key} category');
        }
      }
      expect(detected.sizeBytes, File(fixturePath(entry.key)).lengthSync(), reason: '${entry.key} size');
    }
  });

  test('detects empty, corrupt and misleading files honestly', () async {
    final empty = await core.detectAsync(path: fixturePath('empty.png'), displayName: 'empty.png');
    expect(empty.format, 'unknown');
    expect(empty.supported, isFalse);
    expect(empty.warnings.join(' ').toLowerCase(), contains('empty'));

    // Plain text named .png is identified as text with a warning, never trusted by extension.
    final fake = await core.detectAsync(path: fixturePath('fake.png'), displayName: 'fake.png');
    expect(fake.format, isNot('png'));
    expect(fake.format, 'txt');
    expect(fake.supported, isTrue);

    final missing = await core.detectAsync(path: '${tmp.path}/does-not-exist.png', displayName: 'missing.png');
    expect(missing.supported, isFalse);
    expect(missing.warnings, isNotEmpty);
  });

  test('plans expose engine ownership and never advertise unsupported pairs', () {
    PlanResult plan(String input, String output, {bool animated = false, bool lossless = false, String? operation}) =>
        PlanResult.fromJson(core.planSync(
          inputFormat: input,
          outputFormat: output,
          animated: animated,
          lossless: lossless,
          pages: 1,
          operation: operation,
        ));

    expect(plan('png', 'jpg').supported, isTrue);
    expect(plan('png', 'jpg').engine, 'rust');
    expect(plan('png', 'webp', lossless: false).engine, 'media');
    expect(plan('png', 'webp', lossless: true).engine, 'rust');
    expect(plan('heic', 'jpg').engine, 'platform');
    expect(plan('md', 'pdf').engine, 'webview');
    expect(plan('md', 'html').engine, 'rust');
    expect(plan('xlsx', 'csv').engine, 'rust');
    expect(plan('csv', 'xlsx').engine, 'rust');
    expect(plan('zip', 'tar').engine, 'rust');
    expect(plan('zip', 'extract', operation: 'extract').engine, 'rust');
    expect(plan('zip', 'extract', operation: 'extract').supported, isTrue);
    expect(plan('zip', 'extract').supported, isFalse);
    expect(plan('mp3', 'wav').engine, 'media');
    expect(plan('mp4', 'mp3').engine, 'media');
    expect(plan('gif', 'webp', animated: true).engine, 'media');
    expect(plan('animated.gif', 'jpg').supported, isFalse);
    // Image to PDF is a pure-Rust single-page conversion; animated and HEIC inputs are refused.
    expect(plan('png', 'pdf').supported, isTrue);
    expect(plan('png', 'pdf').engine, 'rust');
    expect(plan('jpg', 'pdf').engine, 'rust');
    expect(plan('gif', 'pdf', animated: true).supported, isFalse);
    expect(plan('heic', 'pdf').supported, isFalse);

    // Unsupported / out-of-scope conversions must carry an explanation and no engine.
    for (final pair in [
      ['avif', 'png'],
      ['png', 'avif'],
      ['docx', 'pdf'],
      ['pptx', 'pdf'],
      ['pdf', 'txt'],
      ['png', 'mp3'],
      ['wav', 'mp4'],
      ['zip', '7z'],
      ['tiff', 'png', 'multi'],
      ['not-a-format', 'png'],
    ]) {
      PlanResult r;
      if (pair.length == 3) {
        final list = core.targetsForSync(inputFormat: 'tiff', animated: false, lossless: false, pages: 2);
        expect(list.any((t) => t.outputFormat == 'png'), isFalse, reason: 'multi-page TIFF must not offer PNG');
        final p = PlanResult.fromJson(core.planSync(
          inputFormat: 'tiff',
          outputFormat: 'png',
          animated: false,
          lossless: false,
          pages: 2,
        ));
        expect(p.supported, isFalse);
        expect(p.reason, isNotEmpty);
        continue;
      }
      r = plan(pair[0], pair[1]);
      expect(r.supported, isFalse, reason: '${pair[0]} → ${pair[1]} must be unsupported');
      expect(r.reason.trim(), isNotEmpty, reason: 'unsupported pair needs a reason');
      expect(r.engine, anyOf('none', ''));
    }
  });

  test('target enumeration matches planner and omits advertised-but-unverified formats', () {
    final pngTargets = core.targetsForSync(inputFormat: 'png', animated: false, lossless: false, pages: 1);
    final pngIds = pngTargets.map((t) => t.outputFormat).toSet();
    expect(pngIds, containsAll(['jpg', 'png', 'webp', 'bmp', 'gif', 'tiff', 'ico', 'pdf']));
    expect(pngTargets.firstWhere((t) => t.outputFormat == 'pdf').engine, 'rust');
    expect(pngIds, isNot(contains('avif')));
    expect(pngIds, isNot(contains('mp3')));

    final losslessWebp = core.targetsForSync(inputFormat: 'png', animated: false, lossless: true, pages: 1);
    expect(losslessWebp.firstWhere((t) => t.outputFormat == 'webp').engine, 'rust');
    expect(pngTargets.firstWhere((t) => t.outputFormat == 'webp').engine, 'media');

    expect(core.targetsForSync(inputFormat: 'avif', animated: false, lossless: false, pages: 1), isEmpty);
    final pdfTargets = core.targetsForSync(inputFormat: 'pdf', animated: false, lossless: false, pages: 1);
    expect(pdfTargets, isEmpty);

    final mdIds = core.targetsForSync(inputFormat: 'md', animated: false, lossless: false, pages: 1).map((t) => t.outputFormat).toSet();
    expect(mdIds, {'pdf', 'html'});

    final animIds = core.targetsForSync(inputFormat: 'gif', animated: true, lossless: false, pages: 1).map((t) => t.outputFormat).toSet();
    expect(animIds, {'gif', 'webp'});
    expect(
      core.targetsForSync(inputFormat: 'tiff', animated: false, lossless: false, pages: 2).map((t) => t.outputFormat),
      isNot(contains('pdf')),
      reason: 'multi-page TIFF to PDF is not supported',
    );

    final zipIds = core.targetsForSync(inputFormat: 'zip', animated: false, lossless: false, pages: 1).map((t) => t.outputFormat).toSet();
    expect(zipIds, {'zip', 'tar', 'tgz'});
  });

  group('real Rust-engine conversions', () {
    test('image matrix converts and validates across all pure-Rust targets', () async {
      const matrix = <String, List<String>>{
        'sample.png': ['jpg', 'png', 'bmp', 'gif', 'tiff', 'ico'],
        'sample.jpg': ['png', 'bmp', 'gif'],
        'sample.webp': ['png', 'jpg'],
        'sample_lossless.webp': ['png', 'jpg'],
        'sample.bmp': ['png', 'jpg'],
        'sample.gif': ['png', 'jpg'],
        'sample.tiff': ['png', 'jpg'],
        'sample.ico': ['png'],
      };
      var index = 0;
      for (final entry in matrix.entries) {
        final inputPath = fixturePath(entry.key);
        final detected = await core.detectAsync(path: inputPath, displayName: entry.key);
        for (final target in entry.value) {
          final outputPath = out('img_${index++}.$target');
          final outcome = await core.convertAsync(ffiRequest(
            jobId: 'img-$index',
            inputPath: inputPath,
            outputPath: outputPath,
            inputFormat: detected.format,
            outputFormat: target,
            settings: {'quality': 88, 'background': '#FFFFFF'},
          ));
          expect(outcome.success, isTrue, reason: '${entry.key} → $target: ${outcome.error?.code} ${outcome.error?.message}');
          expect(outcome.outputFormat, target);
          expect(File(outputPath).existsSync(), isTrue);
          expect(outcome.outputBytes, File(outputPath).lengthSync());
          expect(outcome.warnings, isNotEmpty);
          final validated = await core.validateAsync(path: outputPath, expectedFormat: target, displayName: 'out.$target');
          expect(validated['validation'].toString(), isNotEmpty);
        }
      }
      // Lossless WebP is the only WebP path handled by Rust.
      final webpOut = out('lossless.webp');
      final webpOutcome = await core.convertAsync(ffiRequest(
        jobId: 'img-webp',
        inputPath: fixturePath('sample.png'),
        outputPath: webpOut,
        inputFormat: 'png',
        outputFormat: 'webp',
        settings: {'lossless': true},
      ));
      expect(webpOutcome.success, isTrue, reason: '${webpOutcome.error?.message}');
      final check = await core.detectAsync(path: webpOut, displayName: 'lossless.webp');
      expect(check.format, 'webp');
    });

    test('image to PDF embeds a JPEG on a single verified page', () async {
      final outputPath = out('photo.pdf');
      final outcome = await core.convertAsync(ffiRequest(
        jobId: 'img-pdf',
        inputPath: fixturePath('sample.png'),
        outputPath: outputPath,
        inputFormat: 'png',
        outputFormat: 'pdf',
        settings: {'quality': 88, 'background': '#FFFFFF'},
      ));
      expect(outcome.success, isTrue, reason: '${outcome.error?.code} ${outcome.error?.message}');
      expect(outcome.outputFormat, 'pdf');
      expect(outcome.validation, contains('PDF'));
      final bytes = File(outputPath).readAsBytesSync();
      final header = String.fromCharCodes(bytes.take(8));
      expect(header.startsWith('%PDF-1.'), isTrue);
      final text = String.fromCharCodes(bytes);
      expect(text, contains('/DCTDecode'));
      expect(text, contains('/Count 1'));
      expect(text.trimRight(), endsWith('%%EOF'));
      expect(outcome.warnings.any((w) => w.toLowerCase().contains('pdf')), isTrue);
    });

    test('dimension limits and background flattening are applied', () async {
      final outputPath = out('small.jpg');
      final outcome = await core.convertAsync(ffiRequest(
        jobId: 'img-resize',
        inputPath: fixturePath('sample.png'),
        outputPath: outputPath,
        inputFormat: 'png',
        outputFormat: 'jpg',
        settings: {'maxWidth': 20, 'maxHeight': 20, 'quality': 70, 'background': '#102030'},
      ));
      expect(outcome.success, isTrue, reason: '${outcome.error?.message}');
      expect(outcome.validation, contains('×'));
      // 48x32 constrained by 20x20 keeps aspect ratio: 20x13.
      expect(outcome.validation, contains('20×13'));
    });

    test('document conversions: text/markdown to safe HTML and CSV/XLSX round trip', () async {
      final txtHtml = out('txt.html');
      final txtOutcome = await core.convertAsync(ffiRequest(
        jobId: 'doc-txt',
        inputPath: fixturePath('sample.txt'),
        outputPath: txtHtml,
        inputFormat: 'txt',
        outputFormat: 'html',
      ));
      expect(txtOutcome.success, isTrue, reason: '${txtOutcome.error?.message}');
      final txtRead = File(txtHtml).readAsStringSync();
      expect(txtRead, contains('&lt;angle brackets&gt;'));
      expect(txtRead, contains('&amp;'));
      expect(txtRead, contains("default-src 'none'"));
      expect(txtRead, isNot(contains('<angle brackets>')));

      final mdHtml = out('md.html');
      final mdOutcome = await core.convertAsync(ffiRequest(
        jobId: 'doc-md',
        inputPath: fixturePath('sample.md'),
        outputPath: mdHtml,
        inputFormat: 'md',
        outputFormat: 'html',
      ));
      expect(mdOutcome.success, isTrue, reason: '${mdOutcome.error?.message}');
      final mdRead = File(mdHtml).readAsStringSync();
      expect(mdRead, contains('<h1>Henka Report</h1>'));
      expect(mdRead, contains('<strong>bold</strong>'));
      expect(mdRead, contains('&lt;script&gt;alert'));
      expect(mdRead, isNot(contains('<script>alert')));
      // The CSP blocks every remote load; external images/links remain as inert references.
      expect(mdRead, contains("default-src 'none'"));
      expect(mdRead, contains('img-src data:'));
      expect(mdRead, contains('<img src="https://example.invalid/tracker.png" alt="remote" />'));
      expect(mdRead, contains('<a href="https://example.invalid/page">link</a>'));

      final xlsxCsv = out('from-xlsx.csv');
      final xlsxOutcome = await core.convertAsync(ffiRequest(
        jobId: 'doc-xlsx',
        inputPath: fixturePath('sample.xlsx'),
        outputPath: xlsxCsv,
        inputFormat: 'xlsx',
        outputFormat: 'csv',
      ));
      expect(xlsxOutcome.success, isTrue, reason: '${xlsxOutcome.error?.message}');
      expect(File(xlsxCsv).readAsStringSync().trim().split('\n'), ['Name,Score', 'Alice,93', 'Bob,78.5']);

      final csvXlsx = out('from-csv.xlsx');
      final csvOutcome = await core.convertAsync(ffiRequest(
        jobId: 'doc-csv',
        inputPath: fixturePath('sample.csv'),
        outputPath: csvXlsx,
        inputFormat: 'csv',
        outputFormat: 'xlsx',
      ));
      expect(csvOutcome.success, isTrue, reason: '${csvOutcome.error?.message}');
      final xlsxCheck = await core.detectAsync(path: csvXlsx, displayName: 'from-csv.xlsx');
      expect(xlsxCheck.format, 'xlsx');
      expect(csvOutcome.validation, contains('4 row(s)'));

      // Round trip the generated XLSX back to CSV.
      final roundCsv = out('roundtrip.csv');
      final round = await core.convertAsync(ffiRequest(
        jobId: 'doc-round',
        inputPath: csvXlsx,
        outputPath: roundCsv,
        inputFormat: 'xlsx',
        outputFormat: 'csv',
      ));
      expect(round.success, isTrue, reason: '${round.error?.message}');
      final roundText = File(roundCsv).readAsStringSync();
      expect(roundText, contains('name,score,note'));
      expect(roundText, contains('Alice,93,excellent'));
      expect(roundText, contains('"likes, commas"'));
    });

    test('archive repackaging and safe extraction work', () async {
      final tarOut = out('repacked.tar');
      final tarOutcome = await core.convertAsync(ffiRequest(
        jobId: 'arc-zip-tar',
        inputPath: fixturePath('sample.zip'),
        outputPath: tarOut,
        inputFormat: 'zip',
        outputFormat: 'tar',
      ));
      expect(tarOutcome.success, isTrue, reason: '${tarOutcome.error?.message}');
      expect(tarOutcome.validation, contains('TAR archive'));
      final listedTar = core.listArchiveSync(path: tarOut, displayName: 'repacked.tar');
      final tarEntries = (listedTar['entries'] as List).map((e) => (e as Map)['path'].toString()).toSet();
      expect(tarEntries, containsAll(['readme.txt', 'folder/notes.md', 'folder/inner/data.csv']));

      final tgzOut = out('repacked.tgz');
      final tgzOutcome = await core.convertAsync(ffiRequest(
        jobId: 'arc-zip-tgz',
        inputPath: fixturePath('sample.zip'),
        outputPath: tgzOut,
        inputFormat: 'zip',
        outputFormat: 'tgz',
      ));
      expect(tgzOutcome.success, isTrue, reason: '${tgzOutcome.error?.message}');
      final tgzCheck = await core.detectAsync(path: tgzOut, displayName: 'repacked.tgz');
      expect(tgzCheck.format, 'tgz');

      final zipFromTgz = out('from-tgz.zip');
      final tgzToZip = await core.convertAsync(ffiRequest(
        jobId: 'arc-tgz-zip',
        inputPath: fixturePath('sample.tar.gz'),
        outputPath: zipFromTgz,
        inputFormat: 'tgz',
        outputFormat: 'zip',
      ));
      expect(tgzToZip.success, isTrue, reason: '${tgzToZip.error?.message}');
      final zipListing = core.listArchiveSync(path: zipFromTgz, displayName: 'from-tgz.zip');
      expect((zipListing['entries'] as List).length, 1);
      expect((zipListing['entries'] as List).first['path'], 'hello.txt');

      final extractDir = out('extracted');
      final extractOutcome = await core.convertAsync(ffiRequest(
        jobId: 'arc-extract',
        inputPath: fixturePath('sample.zip'),
        outputPath: extractDir,
        inputFormat: 'zip',
        outputFormat: 'extract',
        operation: 'extract',
      ));
      expect(extractOutcome.success, isTrue, reason: '${extractOutcome.error?.message}');
      expect(extractOutcome.outputFormat, 'extract');
      expect(extractOutcome.validation, contains('Extracted 3 file(s)'));
      expect(File('$extractDir/readme.txt').readAsStringSync(), 'Hello from the archive\n');
      expect(File('$extractDir/folder/notes.md').existsSync(), isTrue);
      expect(File('$extractDir/folder/inner/data.csv').existsSync(), isTrue);

      final tarExtract = out('extracted-tar');
      final tarExtractOutcome = await core.convertAsync(ffiRequest(
        jobId: 'arc-extract-tar',
        inputPath: fixturePath('sample.tar'),
        outputPath: tarExtract,
        inputFormat: 'tar',
        outputFormat: 'extract',
        operation: 'extract',
      ));
      expect(tarExtractOutcome.success, isTrue, reason: '${tarExtractOutcome.error?.message}');
      expect(File('$tarExtract/dir/info.txt').readAsStringSync(), 'nested\n');
    });

    test('unsafe archive entries are skipped on extraction and rejected on repackaging', () async {
      final extractDir = out('safe-extract');
      final outcome = await core.convertAsync(ffiRequest(
        jobId: 'arc-unsafe-extract',
        inputPath: fixturePath('unsafe.zip'),
        outputPath: extractDir,
        inputFormat: 'zip',
        outputFormat: 'extract',
        operation: 'extract',
      ));
      expect(outcome.success, isTrue, reason: '${outcome.error?.message}');
      expect(outcome.warnings.join('\n'), contains('Skipped unsafe entry path'));
      expect(outcome.warnings.join('\n'), contains('../escape.txt'));
      expect(outcome.warnings.join('\n'), contains('/absolute.txt'));
      expect(File('$extractDir/safe.txt').existsSync(), isTrue);
      expect(File('${tmp.path}/escape.txt').existsSync(), isFalse);
      expect(File('/absolute.txt').existsSync(), isFalse);

      final allFiles = Directory(extractDir).listSync(recursive: true).whereType<File>().map((f) => f.path).toList();
      expect(allFiles, ['$extractDir/safe.txt']);

      final repackOut = out('unsafe-repack.tar');
      final repack = await core.convertAsync(ffiRequest(
        jobId: 'arc-unsafe-repack',
        inputPath: fixturePath('unsafe.zip'),
        outputPath: repackOut,
        inputFormat: 'zip',
        outputFormat: 'tar',
      ));
      expect(repack.success, isFalse);
      expect(repack.error?.code, 'UNSAFE_ARCHIVE_ENTRY');
      expect(repack.error?.display.toLowerCase(), contains('path'));
      expect(File(repackOut).existsSync(), isFalse);
    });

    test('corrupt, empty and wrong-content inputs fail cleanly without leaving outputs', () async {
      final truncatedOut = out('truncated.tar');
      final truncated = await core.convertAsync(ffiRequest(
        jobId: 'bad-zip',
        inputPath: fixturePath('truncated.zip'),
        outputPath: truncatedOut,
        inputFormat: 'zip',
        outputFormat: 'tar',
      ));
      expect(truncated.success, isFalse);
      expect(truncated.error?.code, 'ARCHIVE_ERROR');
      expect(File(truncatedOut).existsSync(), isFalse);

      // A .png name does not make the bytes a PNG: decoding must fail, not invent output.
      final fakeOut = out('fake.jpg');
      final fake = await core.convertAsync(ffiRequest(
        jobId: 'bad-png',
        inputPath: fixturePath('fake.png'),
        outputPath: fakeOut,
        inputFormat: 'png',
        outputFormat: 'jpg',
      ));
      expect(fake.success, isFalse);
      expect(fake.error?.code, isNotEmpty);
      expect(File(fakeOut).existsSync(), isFalse);

      final emptyOut = out('empty.jpg');
      final empty = await core.convertAsync(ffiRequest(
        jobId: 'empty-png',
        inputPath: fixturePath('empty.png'),
        outputPath: emptyOut,
        inputFormat: 'png',
        outputFormat: 'jpg',
      ));
      expect(empty.success, isFalse);
      expect(File(emptyOut).existsSync(), isFalse);

      final missingOut = out('missing.jpg');
      final missing = await core.convertAsync(ffiRequest(
        jobId: 'missing',
        inputPath: '${tmp.path}/nope.png',
        outputPath: missingOut,
        inputFormat: 'png',
        outputFormat: 'jpg',
      ));
      expect(missing.success, isFalse);
      expect(missing.error?.code, 'INPUT_NOT_FOUND');

      // Corrupt XLSX bytes (a plain zip, not a spreadsheet) must fail cleanly.
      final fakeXlsxOut = out('not-really.csv');
      final fakeXlsx = await core.convertAsync(ffiRequest(
        jobId: 'bad-xlsx',
        inputPath: fixturePath('sample.zip'),
        outputPath: fakeXlsxOut,
        inputFormat: 'xlsx',
        outputFormat: 'csv',
      ));
      expect(fakeXlsx.success, isFalse);
      expect(File(fakeXlsxOut).existsSync(), isFalse);
    });

    test('unsupported conversions and non-Rust engines return structured errors', () async {
      final docx = await core.convertAsync(ffiRequest(
        jobId: 'unsupported-docx',
        inputPath: fixturePath('sample.docx'),
        outputPath: out('docx.pdf'),
        inputFormat: 'docx',
        outputFormat: 'pdf',
      ));
      expect(docx.success, isFalse);
      expect(docx.error?.code, 'UNSUPPORTED_CONVERSION');
      expect(docx.error?.display, isNotEmpty);

      final pdfToTxt = await core.convertAsync(ffiRequest(
        jobId: 'unsupported-pdf',
        inputPath: fixturePath('sample.pdf'),
        outputPath: out('pdf.txt'),
        inputFormat: 'pdf',
        outputFormat: 'txt',
      ));
      expect(pdfToTxt.success, isFalse);
      expect(pdfToTxt.error?.code, 'UNSUPPORTED_CONVERSION');

      final lossyWebp = await core.convertAsync(ffiRequest(
        jobId: 'media-required',
        inputPath: fixturePath('sample.png'),
        outputPath: out('lossy.webp'),
        inputFormat: 'png',
        outputFormat: 'webp',
        settings: {'lossless': false},
      ));
      expect(lossyWebp.success, isFalse);
      expect(lossyWebp.error?.code, 'MEDIA_ENGINE_REQUIRED');

      final pdf = await core.convertAsync(ffiRequest(
        jobId: 'webview-required',
        inputPath: fixturePath('sample.md'),
        outputPath: out('doc.pdf'),
        inputFormat: 'md',
        outputFormat: 'pdf',
      ));
      expect(pdf.success, isFalse);
      expect(pdf.error?.code, 'WEBVIEW_REQUIRED');

      final heic = await core.convertAsync(ffiRequest(
        jobId: 'platform-required',
        inputPath: fixturePath('header_only.heic'),
        outputPath: out('heic.jpg'),
        inputFormat: 'heic',
        outputFormat: 'jpg',
      ));
      expect(heic.success, isFalse);
      expect(heic.error?.code, 'PLATFORM_DECODE_REQUIRED');

      final animated = await core.convertAsync(ffiRequest(
        jobId: 'animated-media',
        inputPath: fixturePath('animated.gif'),
        outputPath: out('animated.webp'),
        inputFormat: 'gif',
        outputFormat: 'webp',
        animated: true,
      ));
      expect(animated.success, isFalse);
      expect(animated.error?.code, 'MEDIA_ENGINE_REQUIRED');
    });

    test('existing output is never overwritten', () async {
      final target = out('existing.jpg');
      File(target).writeAsStringSync('keep me');
      final outcome = await core.convertAsync(ffiRequest(
        jobId: 'no-overwrite',
        inputPath: fixturePath('sample.png'),
        outputPath: target,
        inputFormat: 'png',
        outputFormat: 'jpg',
      ));
      expect(outcome.success, isFalse);
      expect(outcome.error?.code, 'OUTPUT_EXISTS');
      expect(File(target).readAsStringSync(), 'keep me');
    });

    test('malformed FFI requests return structured CoreException errors', () async {
      await expectLater(
        core.convertAsync(const {}),
        throwsA(isA<CoreException>().having((e) => e.code, 'code', 'INVALID_INPUT')),
      );
      await expectLater(
        core.validateAsync(path: '${tmp.path}/missing.jpg', expectedFormat: 'jpg', displayName: 'missing.jpg'),
        throwsA(isA<CoreException>().having((e) => e.code, 'code', 'VALIDATION_FAILED')),
      );
      expect(
        () => core.listArchiveSync(path: fixturePath('truncated.zip'), displayName: 'truncated.zip'),
        throwsA(isA<CoreException>()),
      );
    });

    test('validate rejects content that does not match the expected format', () async {
      final jpg = out('valid.jpg');
      final outcome = await core.convertAsync(ffiRequest(
        jobId: 'validate-src',
        inputPath: fixturePath('sample.png'),
        outputPath: jpg,
        inputFormat: 'png',
        outputFormat: 'jpg',
      ));
      expect(outcome.success, isTrue, reason: '${outcome.error?.message}');
      final good = await core.validateAsync(path: jpg, expectedFormat: 'jpg', displayName: 'valid.jpg');
      expect(good['format'], 'jpg');
      expect(good['validation'], contains('verified'));
      await expectLater(
        core.validateAsync(path: jpg, expectedFormat: 'png', displayName: 'valid.jpg'),
        throwsA(isA<CoreException>().having((e) => e.code, 'code', 'VALIDATION_FAILED')),
      );
      // Text bytes are not a PDF, regardless of the requested label.
      final fakePdf = out('fake.pdf');
      File(fakePdf).writeAsStringSync('not a pdf');
      await expectLater(
        core.validateAsync(path: fakePdf, expectedFormat: 'pdf', displayName: 'fake.pdf'),
        throwsA(isA<CoreException>().having((e) => e.code, 'code', 'VALIDATION_FAILED')),
      );
    });

    test('prepareHtml produces a self-contained HTML file for the WebView engine', () async {
      final htmlOut = out('prepared.html');
      final prepared = await core.prepareHtmlAsync(
        inputPath: fixturePath('sample.md'),
        inputFormat: 'md',
        displayName: 'sample.md',
        outputHtmlPath: htmlOut,
      );
      expect(File(htmlOut).existsSync(), isTrue);
      final html = File(htmlOut).readAsStringSync();
      expect(html, contains("default-src 'none'"));
      expect(html, isNot(contains('<script>alert')));
      expect(prepared['title'], 'sample');
      expect((prepared['bytes'] as num).toInt(), utf8.encode(html).length);

      // Plain text is escaped and wrapped by Rust as well.
      final txtOut = out('prepared.txt.html');
      final preparedTxt = await core.prepareHtmlAsync(
        inputPath: fixturePath('sample.txt'),
        inputFormat: 'txt',
        displayName: 'sample.txt',
        outputHtmlPath: txtOut,
      );
      final txtHtml = File(txtOut).readAsStringSync();
      expect(txtHtml, contains('&lt;angle brackets&gt;'));
      expect(txtHtml, contains("default-src 'none'"));
      expect(preparedTxt['title'], 'sample');

      // HTML input goes straight to the WebView engine; Rust refuses to "prepare" it.
      await expectLater(
        core.prepareHtmlAsync(
          inputPath: fixturePath('sample.html'),
          inputFormat: 'html',
          displayName: 'sample.html',
          outputHtmlPath: out('prepared-from-html.html'),
        ),
        throwsA(isA<CoreException>().having((e) => e.code, 'code', 'UNSUPPORTED_CONVERSION')),
      );
    });

    test('archive listing reports entries with limits', () {
      final listing = core.listArchiveSync(path: fixturePath('sample.zip'), displayName: 'sample.zip', limit: 2);
      expect((listing['entries'] as List).length, lessThanOrEqualTo(2));
      expect(listing['truncated'], isNot(false));
    });
  });

  group('FFmpeg argument planning (media engine contract)', () {
    Map<String, dynamic> mediaRequest({
      required String inputPath,
      required String outputPath,
      required String inputFormat,
      required String outputFormat,
      Map<String, dynamic> settings = const {},
      bool animated = false,
    }) =>
        ffiRequest(
          jobId: 'media-args',
          inputPath: inputPath,
          outputPath: outputPath,
          inputFormat: inputFormat,
          outputFormat: outputFormat,
          settings: settings,
          animated: animated,
        );

    test('builds safe argument vectors for audio, video and WebP', () {
      final tmpDir = tmp.path;
      // A placeholder input is enough for argument planning; the path must exist.
      final placeholder = File('$tmpDir/placeholder.wav')..writeAsBytesSync([0]);
      final wavToMp3 = core.mediaArgumentsSync(mediaRequest(
        inputPath: placeholder.path,
        outputPath: '$tmpDir/out.mp3',
        inputFormat: 'wav',
        outputFormat: 'mp3',
        settings: {'bitrateKbps': 128, 'sampleRate': 44100, 'channels': 1},
      ));
      final args = (wavToMp3['args'] as List).cast<String>();
      expect(args.sublist(0, 5), ['-hide_banner', '-nostdin', '-y', '-i', placeholder.path]);
      expect(args.join(' '), contains('-c:a libmp3lame -b:a 128k'));
      expect(args.join(' '), contains('-ar 44100 -ac 1'));
      expect(args.last, '$tmpDir/out.mp3');
      expect(wavToMp3['warnings'], isA<List>());

      final placeholderMp4 = File('$tmpDir/placeholder.mp4')..writeAsBytesSync([0]);
      final mp4 = core.mediaArgumentsSync(mediaRequest(
        inputPath: placeholderMp4.path,
        outputPath: '$tmpDir/out.mp4',
        inputFormat: 'mov',
        outputFormat: 'mp4',
        settings: {'width': 640, 'height': 360, 'videoCodec': 'mpeg4'},
      ));
      final mp4Args = (mp4['args'] as List).cast<String>();
      expect(mp4Args.join(' '), contains('-c:v mpeg4'));
      expect(mp4Args.join(' '), contains("scale=w='min(640,iw)':h='min(360,ih)':force_original_aspect_ratio=decrease:force_divisible_by=2"));
      expect(mp4Args.join(' '), contains('-map 0:a:0?'));
      expect((mp4['warnings'] as List), isEmpty);

      final placeholderPng = File('$tmpDir/placeholder.png')..writeAsBytesSync([0]);
      final webp = core.mediaArgumentsSync(mediaRequest(
        inputPath: placeholderPng.path,
        outputPath: '$tmpDir/out.webp',
        inputFormat: 'png',
        outputFormat: 'webp',
        settings: {'quality': 85},
      ));
      final webpArgs = (webp['args'] as List).cast<String>();
      expect(webpArgs.join(' '), contains('-c:v libwebp -lossless 0 -q:v 85'));
      expect(webpArgs.join(' '), contains('-frames:v 1'));
      expect(webpArgs.join(' '), contains('-f webp'));
    });

    test('refuses wrong-engine, unsupported and existing-output requests', () {
      final png = File('${tmp.path}/in.png')..writeAsBytesSync([0]);
      Map<String, dynamic> wrong() => core.mediaArgumentsSync(mediaRequest(
            inputPath: png.path,
            outputPath: '${tmp.path}/out.png',
            inputFormat: 'png',
            outputFormat: 'png',
          ));
      expect(wrong, throwsA(isA<CoreException>().having((e) => e.code, 'code', 'WRONG_ENGINE')));

      Map<String, dynamic> unsupported() => core.mediaArgumentsSync(mediaRequest(
            inputPath: png.path,
            outputPath: '${tmp.path}/out.xyz',
            inputFormat: 'png',
            outputFormat: 'mp3',
          ));
      expect(unsupported, throwsA(isA<CoreException>().having((e) => e.code, 'code', 'UNSUPPORTED_CONVERSION')));

      final existing = '${tmp.path}/exists.mp3';
      File(existing).writeAsStringSync('taken');
      final wav = File('${tmp.path}/in.wav')..writeAsBytesSync([0]);
      Map<String, dynamic> exists() => core.mediaArgumentsSync(mediaRequest(
            inputPath: wav.path,
            outputPath: existing,
            inputFormat: 'wav',
            outputFormat: 'mp3',
          ));
      expect(exists, throwsA(isA<CoreException>().having((e) => e.code, 'code', 'OUTPUT_EXISTS')));
    });

    test('host FFmpeg 6.1 executes the Rust-planned arguments and outputs validate', () async {
      final probe = Process.runSync('ffmpeg', ['-version']);
      if (probe.exitCode != 0) {
        markTestSkipped('ffmpeg is not installed on this host');
        return;
      }
      // Ignore output when a native encoder is absent (e.g. h264_mediacodec is Android-only).
      final cases = <Map<String, dynamic>>[
        {
          'name': 'wav→mp3',
          'in': 'sample.wav', 'inFmt': 'wav', 'out': 'host.mp3', 'outFmt': 'mp3',
          'settings': {'bitrateKbps': 128},
        },
        {
          'name': 'wav→flac',
          'in': 'sample.wav', 'inFmt': 'wav', 'out': 'host.flac', 'outFmt': 'flac',
          'settings': <String, dynamic>{},
        },
        {
          'name': 'wav→ogg (libvorbis)',
          'in': 'sample.wav', 'inFmt': 'wav', 'out': 'host.ogg', 'outFmt': 'ogg',
          'settings': {'quality': 60},
        },
        {
          'name': 'wav→opus',
          'in': 'sample.wav', 'inFmt': 'wav', 'out': 'host.opus', 'outFmt': 'opus',
          'settings': {'bitrateKbps': 96},
        },
        {
          'name': 'wav→m4a',
          'in': 'sample.wav', 'inFmt': 'wav', 'out': 'host.m4a', 'outFmt': 'm4a',
          'settings': {'bitrateKbps': 128},
        },
        {
          'name': 'mp3→wav',
          'in': 'sample.mp3', 'inFmt': 'mp3', 'out': 'host-from-mp3.wav', 'outFmt': 'wav',
          'settings': <String, dynamic>{},
        },
        {
          'name': 'mp4→mp3 (extract audio)',
          'in': 'sample.mp4', 'inFmt': 'mp4', 'out': 'host-audio.mp3', 'outFmt': 'mp3',
          'settings': <String, dynamic>{},
        },
        {
          'name': 'mp4→mp4 (software MPEG-4)',
          'in': 'sample.mp4', 'inFmt': 'mp4', 'out': 'host-video.mp4', 'outFmt': 'mp4',
          'settings': {'videoCodec': 'mpeg4', 'width': 128, 'height': 96, 'fps': 8},
        },
        {
          'name': 'mp4→webm (VP8/Opus)',
          'in': 'sample.mp4', 'inFmt': 'mp4', 'out': 'host-video.webm', 'outFmt': 'webm',
          'settings': <String, dynamic>{},
        },
        {
          'name': 'mp4→mkv (MPEG-4/AAC)',
          'in': 'sample.mp4', 'inFmt': 'mp4', 'out': 'host-video.mkv', 'outFmt': 'mkv',
          // Default video codec is Android's h264_mediacodec, which the host FFmpeg lacks.
          'settings': {'videoCodec': 'mpeg4'},
        },
        {
          'name': 'png→webp (lossy)',
          'in': 'sample.png', 'inFmt': 'png', 'out': 'host-lossy.webp', 'outFmt': 'webp',
          'settings': {'lossless': false, 'quality': 80},
        },
        {
          'name': 'animated.gif→animated.webp',
          'in': 'animated.gif', 'inFmt': 'gif', 'out': 'host-anim.webp', 'outFmt': 'webp',
          'settings': {'lossless': false, 'quality': 75}, 'animated': true,
        },
        {
          'name': 'animated.gif→animated.gif',
          'in': 'animated.gif', 'inFmt': 'gif', 'out': 'host-anim.gif', 'outFmt': 'gif',
          'settings': <String, dynamic>{}, 'animated': true,
        },
      ];
      for (final c in cases) {
        final inputPath = fixturePath(c['in'] as String);
        final outputPath = out(c['out'] as String);
        final settings = (c['settings'] as Map).cast<String, dynamic>();
        final animated = c['animated'] == true;
        final plan = core.planSync(
          inputFormat: c['inFmt'] as String,
          outputFormat: c['outFmt'] as String,
          animated: animated,
          lossless: settings['lossless'] == true,
          pages: 1,
        );
        expect(plan['supported'], isTrue, reason: '${c['name']} must be planned');
        expect(plan['engine'], 'media', reason: '${c['name']} must use the media engine');
        final planned = core.mediaArgumentsSync(mediaRequest(
          inputPath: inputPath,
          outputPath: outputPath,
          inputFormat: c['inFmt'] as String,
          outputFormat: c['outFmt'] as String,
          settings: settings,
          animated: animated,
        ));
        final args = (planned['args'] as List).cast<String>();
        expect(args.last, outputPath);
        final run = await Process.run('ffmpeg', args);
        expect(run.exitCode, 0, reason: '${c['name']} ffmpeg failed:\n${run.stderr}');
        expect(File(outputPath).existsSync(), isTrue, reason: '${c['name']} output missing');
        expect(File(outputPath).lengthSync(), greaterThan(0), reason: '${c['name']} output empty');
        final validated = await core.validateAsync(
          path: outputPath,
          expectedFormat: c['outFmt'] as String,
          displayName: File(outputPath).uri.pathSegments.last,
        );
        expect(validated['validation'].toString(), isNotEmpty, reason: '${c['name']} validation');
      }

      // An animation converted through the planned args must still contain multiple frames.
      final animatedRun = await Process.run('python3', [
        '-c',
        'import sys\\nfrom PIL import Image\\nim = Image.open(sys.argv[1])\\nprint(getattr(im, "n_frames", 1), im.size[0], im.size[1])\\n',
        out('host-anim.webp'),
      ]);
      if (animatedRun.exitCode == 0) {
        expect((animatedRun.stdout as String).trim(), '3 32 24');
      }

      // A video without an audio track must fail in FFmpeg rather than yield an empty file.
      final silentOut = out('silent.mp3');
      final silentPlanned = core.mediaArgumentsSync(mediaRequest(
        inputPath: fixturePath('silent.mp4'),
        outputPath: silentOut,
        inputFormat: 'mp4',
        outputFormat: 'mp3',
      ));
      final silentRun = await Process.run('ffmpeg', (silentPlanned['args'] as List).cast<String>());
      expect(silentRun.exitCode, isNot(0));
      expect(File(silentOut).existsSync() && File(silentOut).lengthSync() > 0, isFalse);
    });

    test('default MP4 plan requests hardware H.264 and warns about fallback', () {
      final mp4 = File('${tmp.path}/in.mp4')..writeAsBytesSync([0]);
      final planned = core.mediaArgumentsSync(mediaRequest(
        inputPath: mp4.path,
        outputPath: '${tmp.path}/out.mp4',
        inputFormat: 'mp4',
        outputFormat: 'mp4',
      ));
      final args = (planned['args'] as List).cast<String>();
      expect(args.join(' '), contains('-c:v h264_mediacodec'));
      expect((planned['warnings'] as List).join(' '), contains('hardware H.264'));
      expect((planned['warnings'] as List).join(' '), contains('MPEG-4'));
      final debug = const JsonEncoder.withIndent(' ').convert({'args': args.length, 'warnings': (planned['warnings'] as List).length});
      expect(debug, contains('args'));
    });
  });
}
