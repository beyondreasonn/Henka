// Controller, queue, persistence, platform-engine and online-flow tests.
//
// Rust conversions run for real through the host FFI library. The Kotlin side is imitated by
// FakePlatform (test_support.dart), which records every MethodChannel call and can hold, fail
// or cancel platform engines on demand. Online runs use the real henka-server binary over
// loopback, plus a few scripted HTTP servers for hostile responses.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:henka/models.dart';
import 'package:henka/state/app_controller.dart';

import 'test_support.dart';

Future<ConvertJob> stagedJob(
  ControllerHarness h,
  String fixtureName,
  String outputFormat, {
  ConvertSettings settings = const ConvertSettings(),
  bool online = false,
  String? id,
  String? operation,
}) async {
  final src = fixturePath(fixtureName);
  final dir = Directory('${h.controller.cacheDir}/henka/inputs')..createSync(recursive: true);
  final staged = '${dir.path}/${newId('in')}-$fixtureName';
  File(src).copySync(staged);
  final job = await makeJob(
    core: h.core,
    inputPath: src,
    outputFormat: outputFormat,
    settings: settings,
    online: online,
    id: id,
    operation: operation,
  );
  job.stagedInputPath = staged;
  // Allow the fake platform to re-stage the original file if the staged copy disappears.
  h.platform.inputSources[job.inputUri] = src;
  return job;
}

Future<ConvertJob> waitJobFinished(ControllerHarness h, String id, {Duration timeout = const Duration(seconds: 20)}) async {
  await waitUntil(() {
    final job = h.controller.jobById(id);
    return job != null && JobStatus.isFinished(job.status);
  }, timeout: timeout, reason: 'job $id to finish');
  return h.controller.jobById(id)!;
}

Future<void> waitIdle(ControllerHarness h, {Duration timeout = const Duration(seconds: 10)}) =>
    waitUntil(() => h.controller.activeJobId == null, timeout: timeout, reason: 'queue pump to go idle');

Future<void> waitRunning(ControllerHarness h, String id) => waitUntil(() {
      final job = h.controller.jobById(id);
      return job != null && job.status == JobStatus.running && h.controller.activeJobId == id;
    }, reason: 'job $id to start running');

String readPersisted(ControllerHarness h, String name) => File('${h.platform.filesDir}/henka/$name.json').readAsStringSync();

bool anyPersistedFileContains(ControllerHarness h, String needle) {
  final dir = Directory('${h.platform.filesDir}/henka');
  if (!dir.existsSync()) return false;
  for (final entity in dir.listSync()) {
    if (entity is File) {
      try {
        if (entity.readAsStringSync().contains(needle)) return true;
      } catch (_) {}
    }
  }
  return false;
}

void main() {
  group('startup and persistence', () {
    test('init loads paths, device info and core version', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      expect(c.initialized, isTrue);
      expect(c.filesDir, h.platform.filesDir);
      expect(c.cacheDir, h.platform.cacheDir);
      expect(c.coreVersion, 'henka-core/0.1.0');
      expect(c.coreUnavailableReason, isEmpty);
      expect(c.settings.onlineEnabled, isFalse);
      expect(c.settings.themeMode, 'system');
      expect(c.deviceInfo, isNotNull);
      expect(c.deviceInfo!.primaryAbi, 'arm64-v8a');
      expect(c.deviceInfo!.sdkInt, 35);
      expect(c.deviceInfo!.mediaPackaged, isTrue);
      expect(c.queue, isEmpty);
      expect(c.history, isEmpty);
      expect(Directory('${c.filesDir}/henka').existsSync(), isTrue);
    });

    test('settings are validated before saving and survive a restart', () async {
      final root = makeTempDir('henka_reload_');
      addTearDown(() => deleteTempDir(root));

      final first = await makeController(rootPath: root.path);
      final c1 = first.controller;
      // Non-loopback HTTP is rejected; settings stay untouched.
      await expectLater(
        c1.updateSettings(const AppSettings(onlineEnabled: true, onlineEndpoint: 'http://example.com', onlineToken: 't')),
        throwsA(isA<OnlineConfigException>().having((e) => e.message, 'message', contains('HTTPS'))),
      );
      expect(c1.settings.onlineEnabled, isFalse);
      expect(File('${first.platform.filesDir}/henka/settings.json').existsSync(), isFalse);

      // Credentials in URL and query strings are also refused.
      await expectLater(
        c1.updateSettings(const AppSettings(onlineEnabled: true, onlineEndpoint: 'https://u:p@example.com')),
        throwsA(isA<OnlineConfigException>()),
      );
      await expectLater(
        c1.updateSettings(const AppSettings(onlineEnabled: true, onlineEndpoint: 'https://example.com/?x=1')),
        throwsA(isA<OnlineConfigException>()),
      );

      await c1.updateSettings(const AppSettings(
        onlineEnabled: true,
        onlineEndpoint: 'https://convert.example.com/henka',
        onlineToken: 'token-abc',
        themeMode: 'dark',
      ));
      expect(c1.settings.onlineEnabled, isTrue);
      expect(c1.settings.themeMode, 'dark');
      final saved = readPersisted(first, 'settings');
      expect(saved, contains('https://convert.example.com/henka'));
      expect(saved, contains('token-abc'));
      expect(saved, contains('dark'));
      expect(first.platform.countCalls('getPaths'), 1);
      c1.dispose();
      first.platform.uninstall();

      final second = await makeController(rootPath: root.path);
      addTearDown(second.dispose);
      final c2 = second.controller;
      expect(c2.settings.onlineEnabled, isTrue);
      expect(c2.settings.onlineEndpoint, 'https://convert.example.com/henka');
      expect(c2.settings.onlineToken, 'token-abc');
      expect(c2.settings.themeMode, 'dark');
    });

    test('an invalid persisted online configuration is disabled on load and corrupt JSON is ignored', () async {
      final root = makeTempDir('henka_corrupt_');
      addTearDown(() => deleteTempDir(root));
      final h = await makeController(rootPath: root.path, init: false);
      addTearDown(h.dispose);
      final henkaDir = Directory('${h.platform.filesDir}/henka')..createSync(recursive: true);
      File('${henkaDir.path}/settings.json').writeAsStringSync(jsonEncode({
        'onlineEnabled': true,
        'onlineEndpoint': 'http://insecure.example.com',
        'onlineToken': 't',
        'themeMode': 'neon',
      }));
      File('${henkaDir.path}/queue.json').writeAsStringSync('{not json');
      File('${henkaDir.path}/history.json').writeAsStringSync('{"records": "wrong shape"}');
      await h.controller.init();
      expect(h.controller.initialized, isTrue);
      expect(h.controller.settings.onlineEnabled, isFalse);
      expect(h.controller.settings.onlineEndpoint, 'http://insecure.example.com');
      expect(h.controller.settings.themeMode, 'system');
      expect(h.controller.queue, isEmpty);
      expect(h.controller.history, isEmpty);
    });

    test('running jobs interrupted by app exit are recovered honestly', () async {
      final root = makeTempDir('henka_recover_');
      addTearDown(() => deleteTempDir(root));
      final h = await makeController(rootPath: root.path, init: false);
      addTearDown(h.dispose);
      final henkaDir = Directory('${h.platform.filesDir}/henka')..createSync(recursive: true);

      // An online job that was uploading when the process died cannot be resumed silently.
      final onlineJob = await makeJob(
        core: h.core,
        inputPath: samplePngPath(),
        outputFormat: 'jpg',
        online: true,
      );
      onlineJob
        ..status = JobStatus.running
        ..progress = 30
        ..stage = 'Uploading';
      h.platform.inputSources[onlineJob.inputUri] = samplePngPath();

      // A local job that was running is re-queued. Its staged copy is gone (cache cleared),
      // so the stale path must be dropped and the original re-staged through the platform.
      final localJob = await makeJob(core: h.core, inputPath: samplePngPath(), outputFormat: 'jpg');
      localJob
        ..status = JobStatus.running
        ..progress = 40
        ..stage = 'Encoding'
        ..stagedInputPath = '${h.controller.cacheDir}/henka/inputs/vanished.png';
      h.platform.inputSources[localJob.inputUri] = samplePngPath();

      File('${henkaDir.path}/queue.json').writeAsStringSync(jsonEncode({
        'jobs': [onlineJob.toJson(), localJob.toJson()],
      }));
      await h.controller.init();

      final recoveredOnline = h.controller.jobById(onlineJob.id)!;
      expect(recoveredOnline.status, JobStatus.failed);
      expect(recoveredOnline.errorCode, 'INTERRUPTED');
      expect(recoveredOnline.errorMessage, contains('interrupted'));
      expect(h.controller.history.any((r) => r.id == onlineJob.id && r.status == JobStatus.failed), isTrue);

      final finishedLocal = await waitJobFinished(h, localJob.id);
      await waitIdle(h);
      expect(finishedLocal.status, JobStatus.done, reason: '${finishedLocal.errorCode}: ${finishedLocal.errorMessage}');
      expect(File(finishedLocal.outputPath!).existsSync(), isTrue);
      final stagedCalls = h.platform.calls.where((c) => c['method'] == 'stageInput').toList();
      expect(stagedCalls.any((c) => c['uri'] == localJob.inputUri), isTrue,
          reason: 'missing staged copy must be re-staged from the original URI');
      expect(finishedLocal.stagedInputPath, isNull);
    });
  });

  group('inspection and planning', () {
    test('inspectPicked stages the pick, detects content and discardStaged removes the cache copy', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final uri = h.platform.queuePickFile('sample.png', samplePngPath());
      final picked = await h.controller.platform.pickFiles(mimes: const ['image/*'], multiple: true);
      expect(picked, hasLength(1));
      expect(picked.first.uri, uri);
      final inspected = await h.controller.inspectPicked(picked.first);
      expect(inspected.detected.format, 'png');
      expect(inspected.detected.category, 'image');
      expect(inspected.detected.supported, isTrue);
      expect(inspected.detected.sizeBytes, File(samplePngPath()).lengthSync());
      expect(inspected.stagedPath, startsWith('${h.controller.cacheDir}/henka/inputs/'));
      expect(File(inspected.stagedPath).existsSync(), isTrue);

      await h.controller.discardStaged(inspected);
      expect(File(inspected.stagedPath).existsSync(), isFalse);
      expect(Directory(inspected.stagedPath).existsSync(), isFalse);

      // An unreadable pick surfaces the platform error without leaving state behind.
      h.platform.queuePick('content://henka.test/missing', 'missing.png', 10);
      final missingPick = await h.controller.platform.pickFiles(mimes: const ['image/*']);
      await expectLater(
        h.controller.inspectPicked(missingPick.first),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'INPUT_READ_FAILED')),
      );
    });

    test('targets and online eligibility follow the Rust planner', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;

      final detectedPng = await h.core.detectAsync(path: samplePngPath(), displayName: 'sample.png');
      final pngTargets = c.targetsFor(detectedPng);
      final jpgTarget = pngTargets.firstWhere((t) => t.outputFormat == 'jpg');
      final webpTarget = pngTargets.firstWhere((t) => t.outputFormat == 'webp');
      final losslessWebp = c.targetsFor(detectedPng, lossless: true).firstWhere((t) => t.outputFormat == 'webp');
      expect(jpgTarget.engine, 'rust');
      expect(webpTarget.engine, 'media');
      expect(losslessWebp.engine, 'rust');
      expect(c.planFor(detectedPng, jpgTarget, const ConvertSettings()).engine, 'rust');
      expect(c.targetSupportsOnline(detectedPng, jpgTarget, const ConvertSettings()), isTrue);
      expect(c.targetSupportsOnline(detectedPng, losslessWebp, const ConvertSettings(lossless: true)), isTrue);
      expect(c.targetSupportsOnline(detectedPng, webpTarget, const ConvertSettings(lossless: false)), isFalse);
      expect(c.targetSupportsOnline(detectedPng, jpgTarget, const ConvertSettings(password: 'secret')), isFalse);

      final detectedMd = await h.core.detectAsync(path: fixturePath('sample.md'), displayName: 'sample.md');
      final pdfTarget = c.targetsFor(detectedMd).firstWhere((t) => t.outputFormat == 'pdf');
      expect(pdfTarget.engine, 'webview');
      expect(c.targetSupportsOnline(detectedMd, pdfTarget, const ConvertSettings()), isFalse);

      final detectedZip = await h.core.detectAsync(path: fixturePath('sample.zip'), displayName: 'sample.zip');
      final zipTargets = c.targetsFor(detectedZip);
      expect(zipTargets.map((t) => t.outputFormat), contains('extract'));
      final extractTarget = zipTargets.firstWhere((t) => t.outputFormat == 'extract');
      expect(extractTarget.engine, 'rust');
      expect(c.planFor(detectedZip, extractTarget, const ConvertSettings()).supported, isTrue);
      expect(c.targetSupportsOnline(detectedZip, extractTarget, const ConvertSettings()), isFalse);

      final detectedOutputs = await h.core.detectAsync(path: samplePngPath(), displayName: 'sample.png');
      expect(c.targetsFor(detectedOutputs).map((t) => t.outputFormat), isNot(contains('avif')));
    });
  });

  group('local Rust jobs', () {
    test('PNG → JPG runs end to end, verifies output, and supports save, share and open', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final job = await stagedJob(h, 'sample.png', 'jpg', settings: const ConvertSettings(quality: 82, background: '#FFFFFF'));
      final stagedPath = job.stagedInputPath!;
      await c.enqueueJobs([job]);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);

      expect(done.status, JobStatus.done);
      expect(done.progress, 100);
      expect(done.stage, 'Done');
      expect(done.engine, 'rust');
      expect(done.errorCode, isNull);
      expect(done.validation, isNotEmpty);
      expect(done.warnings.join('\n'), contains('EXIF'));
      expect(done.outputPath, startsWith('${c.cacheDir}/henka/outputs/${job.id}/'));
      final outputFile = File(done.outputPath!);
      expect(outputFile.existsSync(), isTrue);
      expect(outputFile.lengthSync(), done.outputBytes);
      expect(outputFile.lengthSync(), greaterThan(100));
      final bytes = outputFile.readAsBytesSync();
      expect(bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      // Staged input cache copy is removed after success; the original fixture is untouched.
      expect(File(stagedPath).existsSync(), isFalse);
      expect(done.stagedInputPath, isNull);
      expect(File(samplePngPath()).existsSync(), isTrue);

      // History and queue state are persisted and reloadable.
      expect(c.history.first.id, job.id);
      expect(c.history.first.status, JobStatus.done);
      expect(c.history.first.outputPath, done.outputPath);
      final persistedQueue = jsonDecode(readPersisted(h, 'queue')) as Map<String, dynamic>;
      final persistedJobs = persistedQueue['jobs'] as List;
      expect((persistedJobs.first as Map)['status'], 'done');
      expect((persistedJobs.first as Map).containsKey('stagedInputPath'), isFalse);
      expect(readPersisted(h, 'history'), contains(job.id));

      // Save.
      final saved = await c.saveJob(job.id);
      expect(saved.ok, isTrue, reason: saved.message);
      expect(saved.message, contains(done.outputName));
      final saveReq = h.platform.saveRequests.last;
      expect(saveReq['path'], done.outputPath);
      expect(saveReq['suggestedName'], done.outputName);
      expect(saveReq['mime'], 'image/jpeg');
      expect(done.savedUri, startsWith('content://henka.saved/'));
      expect(done.savedName, done.outputName);
      expect(c.history.first.savedUri, done.savedUri);
      expect(readPersisted(h, 'history'), contains('content://henka.saved'));

      // Share.
      final shared = await c.shareJob(job.id);
      expect(shared.ok, isTrue, reason: shared.message);
      expect(h.platform.shareRequests.last['path'], done.outputPath);
      expect(h.platform.shareRequests.last['mime'], 'image/jpeg');
      expect(h.platform.shareRequests.last['title'], done.outputName);
      h.platform.shareOk = false;
      final shareFailed = await c.shareJob(job.id);
      expect(shareFailed.ok, isFalse);
      expect(shareFailed.message, contains('No app'));

      // Open prefers the saved content URI and falls back to the cache file.
      final opened = await c.openJob(job.id);
      expect(opened.ok, isTrue, reason: opened.message);
      expect(h.platform.openRequests.last['method'], 'openSavedUri');
      expect(h.platform.openRequests.last['uri'], done.savedUri);
      expect(h.platform.openRequests.last['mime'], 'image/jpeg');
      h.platform.openSavedOk = false;
      final openedFallback = await c.openJob(job.id);
      expect(openedFallback.ok, isTrue, reason: openedFallback.message);
      expect(h.platform.openRequests.last['method'], 'openFile');
      expect(h.platform.openRequests.last['path'], done.outputPath);
      h.platform.openOk = false;
      final openFailed = await c.openJob(job.id);
      expect(openFailed.ok, isFalse);
      expect(openFailed.message, contains('No app'));

      // Removing history deletes the cached output but not the saved SAF copy.
      await c.removeHistory(job.id);
      expect(c.history, isEmpty);
      expect(c.queue, isEmpty);
      expect(outputFile.existsSync(), isFalse);
    });

    test('save handles cancel and PlatformException; missing outputs report cleanly', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final job = await stagedJob(h, 'sample.png', 'png');
      await c.enqueueJobs([job]);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);

      h.platform.saveCancelled = true;
      final cancelled = await c.saveJob(job.id);
      expect(cancelled.ok, isFalse);
      expect(cancelled.cancelled, isTrue);
      expect(done.savedUri, isNull);

      h.platform.saveCancelled = false;
      h.platform.saveFileError = PlatformException(code: 'SAVE_FAILED', message: 'Not enough room on the SD card.');
      final failed = await c.saveJob(job.id);
      expect(failed.ok, isFalse);
      expect(failed.message, 'Not enough room on the SD card.');
      h.platform.saveFileError = null;

      File(done.outputPath!).deleteSync();
      final missing = await c.saveJob(job.id);
      expect(missing.ok, isFalse);
      expect(missing.message, contains('no longer available'));
      final missingShare = await c.shareJob(job.id);
      expect(missingShare.ok, isFalse);
      final missingOpen = await c.openJob(job.id);
      expect(missingOpen.ok, isFalse);
      h.platform.openSavedOk = false;
      expect((await c.openJob('does-not-exist')).ok, isFalse);
    });

    test('archive extraction runs in Rust and saves as a folder', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final job = await stagedJob(h, 'sample.zip', 'extract', operation: 'extract');
      expect(job.isExtract, isTrue);
      await c.enqueueJobs([job]);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(done.status, JobStatus.done, reason: '${done.errorCode}: ${done.errorMessage}');
      expect(done.engine, 'rust');
      expect(done.validation, contains('Extracted 3 file(s)'));
      final outDir = Directory(done.outputPath!);
      expect(outDir.existsSync(), isTrue);
      expect(File('${outDir.path}/readme.txt').readAsStringSync(), 'Hello from the archive\n');
      expect(File('${outDir.path}/folder/inner/data.csv').existsSync(), isTrue);
      expect(done.outputBytes, greaterThan(0));
      expect(done.warnings.join('\n'), isNotEmpty);

      // Folders cannot be shared/opened directly; they are saved through the directory picker.
      final share = await c.shareJob(job.id);
      expect(share.ok, isFalse);
      expect(share.message, contains('cannot be shared'));
      final open = await c.openJob(job.id);
      expect(open.ok, isFalse);
      expect(open.message, contains('file manager'));

      h.platform.saveDirectoryCancelled = true;
      final cancelled = await c.saveJob(job.id);
      expect(cancelled.cancelled, isTrue);
      h.platform.saveDirectoryCancelled = false;
      h.platform.saveDirectoryError = PlatformException(code: 'SAVE_FAILED', message: 'Folder picker failed.');
      final failed = await c.saveJob(job.id);
      expect(failed.ok, isFalse);
      expect(failed.message, 'Folder picker failed.');
      h.platform.saveDirectoryError = null;

      final saved = await c.saveJob(job.id);
      expect(saved.ok, isTrue, reason: saved.message);
      expect(h.platform.saveRequests.last['method'], 'saveDirectory');
      expect(h.platform.saveRequests.last['path'], done.outputPath);
      expect(h.platform.saveRequests.last['suggestedName'], done.outputName);
      expect(done.savedUri, startsWith('content://henka.tree/'));
      expect(saved.message, contains('Saved folder'));
    });

    test('password-protected ZIP works only with the password, which never reaches disk', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;

      final noPassword = await stagedJob(h, 'encrypted.zip', 'tar');
      await c.enqueueJobs([noPassword]);
      final failed = await waitJobFinished(h, noPassword.id);
      await waitIdle(h);
      expect(failed.status, JobStatus.failed);
      expect(failed.errorCode, 'PASSWORD_REQUIRED');
      expect(failed.errorMessage, contains('password-protected'));
      expect(Directory('${c.cacheDir}/henka/outputs/${noPassword.id}').existsSync(), isFalse);

      const secret = 'henka-secret';
      final withPassword = await stagedJob(
        h,
        'encrypted.zip',
        'tar',
        settings: const ConvertSettings(password: secret),
      );
      final serialized = jsonEncode(withPassword.toJson());
      expect(serialized, isNot(contains(secret)));
      expect((withPassword.toJson()['settings'] as Map).containsKey('password'), isFalse);
      await c.enqueueJobs([withPassword]);
      final done = await waitJobFinished(h, withPassword.id);
      await waitIdle(h);
      expect(done.status, JobStatus.done, reason: '${done.errorCode}: ${done.errorMessage}');
      expect(done.validation, contains('TAR archive'));
      expect(File(done.outputPath!).existsSync(), isTrue);
      expect(anyPersistedFileContains(h, secret), isFalse,
          reason: 'passwords must never be persisted to queue/history/settings files');
      // Error/warning copy may legitimately mention "password"; the JSON field must not exist.
      expect(readPersisted(h, 'queue'), isNot(contains('"password"')));
      expect(readPersisted(h, 'history'), isNot(contains('"password"')));
      expect(anyPersistedFileContains(h, secret), isFalse,
          reason: 'passwords must never be persisted to queue/history/settings files');
    });

    test('unsupported, corrupt and unreadable jobs fail cleanly without invoking platform engines', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;

      final docx = await stagedJob(h, 'sample.docx', 'pdf');
      await c.enqueueJobs([docx]);
      final docxDone = await waitJobFinished(h, docx.id);
      await waitIdle(h);
      expect(docxDone.status, JobStatus.failed);
      expect(docxDone.errorCode, 'UNSUPPORTED_CONVERSION');
      expect(docxDone.errorMessage, isNotEmpty);
      expect(h.platform.countCalls('runPlatformEngine'), 0);
      expect(Directory('${c.cacheDir}/henka/outputs/${docx.id}').existsSync(), isFalse);

      final corrupt = await stagedJob(h, 'corrupt.zip', 'tar');
      await c.enqueueJobs([corrupt]);
      final corruptDone = await waitJobFinished(h, corrupt.id);
      await waitIdle(h);
      expect(corruptDone.status, JobStatus.failed);
      expect(corruptDone.errorCode, 'ARCHIVE_ERROR');
      expect(corruptDone.errorMessage, isNotEmpty);
      expect(Directory('${c.cacheDir}/henka/outputs/${corrupt.id}').existsSync(), isFalse);

      // A zip truncated so badly that it is no longer identifiable is rejected as unsupported.
      final truncated = await stagedJob(h, 'truncated.zip', 'tar');
      await c.enqueueJobs([truncated]);
      final truncatedDone = await waitJobFinished(h, truncated.id);
      await waitIdle(h);
      expect(truncatedDone.status, JobStatus.failed);
      expect(truncatedDone.errorCode, 'UNSUPPORTED_CONVERSION');
      expect(Directory('${c.cacheDir}/henka/outputs/${truncated.id}').existsSync(), isFalse);
      expect(c.history.map((r) => r.id), containsAll([docx.id, corrupt.id, truncated.id]));

      // An input that can no longer be read from its URI fails with the platform error code.
      h.platform.queuePick('content://henka.test/gone', 'gone.png', 12);
      final gone = await makeJob(core: h.core, inputPath: samplePngPath(), outputFormat: 'jpg');
      final goneJob = ConvertJob(
        id: gone.id,
        inputUri: 'content://henka.test/gone',
        inputName: 'gone.png',
        inputFormat: 'png',
        inputLabel: 'PNG',
        category: 'image',
        outputFormat: 'jpg',
        outputLabel: gone.outputLabel,
        outputExtension: 'jpg',
        outputName: 'gone.jpg',
        animated: false,
        pages: 1,
        settings: const ConvertSettings(),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await c.enqueueJobs([goneJob]);
      final goneDone = await waitJobFinished(h, goneJob.id);
      await waitIdle(h);
      expect(goneDone.status, JobStatus.failed);
      expect(goneDone.errorCode, 'INPUT_READ_FAILED');
      expect(goneDone.errorMessage, contains('could not be read'));
    });
  });

  group('platform engine jobs', () {
    test('lossy WebP: progress, cancellation, retry and output save route through the platform channel', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      h.platform.engineMode = EngineMode.hold;
      final job = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false, quality: 80));
      final stagedPath = job.stagedInputPath!;
      await c.enqueueJobs([job]);
      await waitRunning(h, job.id);
      await waitUntil(() => h.platform.engineRuns[job.id] != null, reason: 'platform engine to start');
      await waitUntil(() => job.progress >= 45, reason: 'progress to be polled from platform channel');
      expect(job.engine, 'media');
      final engineArgs = h.platform.callsOf('runPlatformEngine')!;
      expect(engineArgs['jobId'], job.id);
      expect(engineArgs['outputName'], job.outputName);
      final request = h.platform.engineRuns[job.id]!.request;
      expect(request['inputFormat'], 'png');
      expect(request['outputFormat'], 'webp');
      expect(request['animated'], isFalse);

      await c.cancelJob(job.id);
      final cancelled = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(cancelled.status, JobStatus.cancelled);
      expect(cancelled.errorCode, 'CANCELLED');
      expect(h.platform.engineRuns[job.id]!.cancelled, isTrue);
      expect(h.platform.countCalls('cancelPlatformJob'), greaterThanOrEqualTo(1));
      expect(Directory('${c.cacheDir}/henka/outputs/${job.id}').existsSync(), isFalse);
      expect(File(stagedPath).existsSync(), isTrue, reason: 'staged input is kept for retry after cancellation');
      expect(c.history.first.status, JobStatus.cancelled);

      // Retry succeeds once the engine behaves.
      h.platform.engineMode = EngineMode.success;
      h.platform.engineName = 'media';
      h.platform.engineWarnings = ['Simulated platform warning', 'Second warning'];
      await c.retryJob(job.id);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(done.status, JobStatus.done, reason: '${done.errorCode}: ${done.errorMessage}');
      expect(done.engine, 'media');
      expect(done.progress, 100);
      expect(done.validation, contains('Platform output verified'));
      expect(done.warnings, containsAll(['Simulated platform warning', 'Second warning']));
      expect(done.warnings.join('\n'), contains('lossy libwebp'));
      final out = File(done.outputPath!);
      expect(out.existsSync(), isTrue);
      expect(out.readAsStringSync(), 'FAKE-PLATFORM-OUTPUT:webp:${job.id}');
      expect(done.outputBytes, out.lengthSync());
      expect(File(stagedPath).existsSync(), isFalse);
      expect(c.history.first.status, JobStatus.done);

      final saved = await c.saveJob(job.id);
      expect(saved.ok, isTrue, reason: saved.message);
      expect(h.platform.saveRequests.last['mime'], 'image/webp');

      // Completed jobs cannot be retried.
      await expectLater(c.retryJob(job.id), throwsA(isA<StateError>()));
    });

    test('platform failures and missing plugins surface structured error codes', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;

      h.platform.engineMode = EngineMode.fail;
      h.platform.engineFailureCode = 'MEDIA_ERROR';
      h.platform.engineFailureMessage = 'FFmpeg exited with code 1.';
      h.platform.engineWarnings = ['Encoder warning before failure'];
      final first = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([first]);
      final failed = await waitJobFinished(h, first.id);
      await waitIdle(h);
      expect(failed.status, JobStatus.failed);
      expect(failed.errorCode, 'MEDIA_ERROR');
      expect(failed.errorMessage, 'FFmpeg exited with code 1.');
      expect(failed.outputPath, isNull);
      expect(failed.engine, 'media', reason: 'records the engine that was attempted');
      expect(failed.warnings, contains('Encoder warning before failure'));
      expect(Directory('${c.cacheDir}/henka/outputs/${first.id}').existsSync(), isFalse);
      expect(c.history.first.status, JobStatus.failed);

      h.platform.engineMode = EngineMode.throwPlatform;
      final second = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([second]);
      final thrown = await waitJobFinished(h, second.id);
      await waitIdle(h);
      expect(thrown.status, JobStatus.failed);
      expect(thrown.errorCode, 'MEDIA_ENGINE_UNAVAILABLE');
      expect(thrown.errorMessage, contains('FFmpegKit is not available'));

      // A successful platform result whose output file is missing must not be reported as done.
      h.platform.engineMode = EngineMode.success;
      h.platform.engineHandler = (args, run) async => {
            'success': true,
            'engine': 'media',
            'validation': 'claimed success without writing a file',
            'warnings': const <String>[],
          };
      final third = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([third]);
      final missing = await waitJobFinished(h, third.id);
      await waitIdle(h);
      expect(missing.status, JobStatus.failed);
      expect(missing.errorCode, 'VALIDATION_FAILED');
      expect(missing.errorMessage, contains('without producing an output file'));
    });

    test('WebView and platform-decoder jobs are routed to the platform engine', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;

      h.platform.engineMode = EngineMode.success;
      h.platform.engineName = 'webview';
      final pdfJob = await stagedJob(
        h,
        'sample.md',
        'pdf',
        settings: const ConvertSettings(pageSize: 'a4', orientation: 'landscape'),
      );
      await c.enqueueJobs([pdfJob]);
      final pdfDone = await waitJobFinished(h, pdfJob.id);
      await waitIdle(h);
      expect(pdfDone.status, JobStatus.done, reason: '${pdfDone.errorCode}: ${pdfDone.errorMessage}');
      expect(pdfDone.engine, 'webview');
      final webviewRequest = h.platform.engineRuns[pdfJob.id]!.request;
      expect(webviewRequest['inputFormat'], 'md');
      expect(webviewRequest['outputFormat'], 'pdf');
      expect(webviewRequest['settings'], containsPair('pageSize', 'a4'));
      expect(webviewRequest['settings'], containsPair('orientation', 'landscape'));
      expect(pdfDone.warnings.join('\n'), contains('WebView'));

      h.platform.engineName = 'platform';
      final heicJob = await stagedJob(h, 'header_only.heic', 'jpg');
      expect(heicJob.inputFormat, 'heic');
      await c.enqueueJobs([heicJob]);
      final heicDone = await waitJobFinished(h, heicJob.id);
      await waitIdle(h);
      expect(heicDone.status, JobStatus.done, reason: '${heicDone.errorCode}: ${heicDone.errorMessage}');
      expect(heicDone.engine, 'platform');
      expect(h.platform.engineRuns[heicJob.id]!.request['inputFormat'], 'heic');
    });
  });

  group('queue scheduling', () {
    test('jobs run one at a time, in order, and queued jobs can be cancelled or removed', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      var maxRunning = 0;
      c.addListener(() {
        final running = c.queue.where((j) => j.status == JobStatus.running).length;
        if (running > maxRunning) maxRunning = running;
      });

      h.platform.engineMode = EngineMode.hold;
      final first = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      final second = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      final third = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([first, second, third]);
      await waitRunning(h, first.id);
      await waitUntil(() => h.platform.engineRuns[first.id] != null, reason: 'first engine start');
      expect(second.status, JobStatus.queued);
      expect(third.status, JobStatus.queued);
      expect(c.activeCount, 3);
      expect(c.queuedCount, 2);
      expect(h.platform.engineRuns.containsKey(second.id), isFalse);

      // Cancel a queued job: it finishes immediately, later jobs are untouched.
      final secondStaged = second.stagedInputPath!;
      await c.cancelJob(second.id);
      expect(second.status, JobStatus.cancelled);
      expect(second.errorCode, 'CANCELLED');
      expect(File(secondStaged).existsSync(), isTrue);
      expect(c.history.any((r) => r.id == second.id && r.status == JobStatus.cancelled), isTrue);
      expect(first.status, JobStatus.running);

      // Remove another queued job: its staged cache copy is cleaned up and it never runs.
      final thirdStaged = third.stagedInputPath!;
      await c.removeQueuedJob(third.id);
      expect(c.jobById(third.id), isNull);
      expect(File(thirdStaged).existsSync(), isFalse);
      expect(Directory('${c.cacheDir}/henka/outputs/${third.id}').existsSync(), isFalse);
      expect(c.history.any((r) => r.id == third.id), isFalse);

      // Release the held job.
      await h.platform.completeHeldEngine(first.id, success: true);
      final firstDone = await waitJobFinished(h, first.id);
      await waitIdle(h);
      expect(firstDone.status, JobStatus.done, reason: '${firstDone.errorCode}: ${firstDone.errorMessage}');
      expect(c.queue.map((j) => j.id), [first.id, second.id]);
      expect(c.jobById(third.id), isNull);
      expect(h.platform.engineRuns.containsKey(third.id), isFalse);
      expect(maxRunning, 1, reason: 'the queue must never run two jobs at once');
      expect(h.platform.countCalls('runPlatformEngine'), 1);
    });

    test('mixed Rust and platform batch completes sequentially in enqueue order', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      h.platform.engineMode = EngineMode.success;
      h.platform.engineName = 'media';
      final a = await stagedJob(h, 'sample.png', 'jpg');
      final b = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      final d = await stagedJob(h, 'sample.txt', 'html');
      final completionOrder = <String>[];
      final seen = <String>{};
      c.addListener(() {
        for (final job in c.queue) {
          if (job.status == JobStatus.done && seen.add(job.id)) completionOrder.add(job.id);
        }
      });
      await c.enqueueJobs([a, b, d]);
      final doneA = await waitJobFinished(h, a.id);
      final doneB = await waitJobFinished(h, b.id);
      final doneD = await waitJobFinished(h, d.id);
      await waitIdle(h);
      expect(doneA.status, JobStatus.done, reason: '${doneA.errorCode}: ${doneA.errorMessage}');
      expect(doneB.status, JobStatus.done, reason: '${doneB.errorCode}: ${doneB.errorMessage}');
      expect(doneD.status, JobStatus.done, reason: '${doneD.errorCode}: ${doneD.errorMessage}');
      expect(doneA.engine, 'rust');
      expect(doneB.engine, 'media');
      expect(doneD.engine, 'rust');
      expect(completionOrder, [a.id, b.id, d.id]);
      expect(File(doneA.outputPath!).existsSync(), isTrue);
      expect(File(doneB.outputPath!).readAsStringSync(), 'FAKE-PLATFORM-OUTPUT:webp:${b.id}');
      expect(File(doneD.outputPath!).readAsStringSync(), contains('&lt;angle brackets&gt;'));
      expect(c.history.map((r) => r.id).toList(), [d.id, b.id, a.id]);
      expect(c.activeCount, 0);
      expect(c.isBusy, isFalse);
    });

    test('cancelJob is ignored for missing, finished or done jobs', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.cancelJob('missing-id');
      final job = await stagedJob(h, 'sample.png', 'jpg');
      await c.enqueueJobs([job]);
      await waitJobFinished(h, job.id);
      await waitIdle(h);
      await c.cancelJob(job.id);
      expect(job.status, JobStatus.done);
    });
  });

  group('online processing', () {
    test('online settings and consent are enforced before anything leaves the device', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final staged = await stagedJob(h, 'sample.png', 'jpg', online: true);

      await expectLater(
        c.enqueueJobs([staged]),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('consent'))),
      );
      expect(c.queue, isEmpty);

      await expectLater(
        c.enqueueJobs([staged], onlineConsentGiven: true),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('turned off'))),
      );
      expect(c.queue, isEmpty);

      await c.updateSettings(const AppSettings(onlineEnabled: true, onlineEndpoint: 'http://127.0.0.1:9', onlineToken: 't'));
      await expectLater(
        c.enqueueJobs([staged]),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('consent'))),
      );
      expect(c.queue, isEmpty);

      // Non-Rust targets, extraction and passwords are refused for online mode.
      final media = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false), online: true);
      await expectLater(
        c.enqueueJobs([media], onlineConsentGiven: true),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('only available online'))),
      );
      final extract = await stagedJob(h, 'sample.zip', 'extract', operation: 'extract', online: true);
      await expectLater(
        c.enqueueJobs([extract], onlineConsentGiven: true),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('on-device'))),
      );
      final encrypted = await stagedJob(
        h,
        'encrypted.zip',
        'tar',
        settings: const ConvertSettings(password: 'pw'),
        online: true,
      );
      await expectLater(
        c.enqueueJobs([encrypted], onlineConsentGiven: true),
        throwsA(isA<OnlineConsentException>().having((e) => e.message, 'message', contains('on-device'))),
      );
      expect(c.queue, isEmpty);
      expect(h.platform.countCalls('runPlatformEngine'), 0);
    });

    test('online job runs against real henka-server, validates the result and keeps the token out of job files', () async {
      final server = await HostServer.start(token: 'tok-secret-123', maxUploadMb: 2);
      addTearDown(server.stop);
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.updateSettings(AppSettings(
        onlineEnabled: true,
        onlineEndpoint: server.baseUrl,
        onlineToken: 'tok-secret-123',
      ));
      final job = await stagedJob(h, 'sample.png', 'jpg', online: true, settings: const ConvertSettings(quality: 75));
      final stagedPath = job.stagedInputPath!;
      await c.enqueueJobs([job], onlineConsentGiven: true);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(done.status, JobStatus.done, reason: '${done.errorCode}: ${done.errorMessage}');
      expect(done.engine, 'online-rust');
      expect(done.online, isTrue);
      expect(done.validation, isNotEmpty);
      expect(done.warnings, isNotEmpty);
      final out = File(done.outputPath!);
      expect(out.existsSync(), isTrue);
      expect(out.readAsBytesSync().sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      expect(done.outputBytes, out.lengthSync());
      expect(done.errorCode, isNull);
      expect(File(stagedPath).existsSync(), isFalse);
      expect(c.history.first.online, isTrue);
      expect(c.history.first.status, JobStatus.done);
      expect(server.workspaceRoot.existsSync() && server.workspaceRoot.listSync().isEmpty, isTrue);

      // Job/history files never contain the access token.
      expect(readPersisted(h, 'queue'), isNot(contains('tok-secret-123')));
      expect(readPersisted(h, 'history'), isNot(contains('tok-secret-123')));
      // The token is part of the app-private settings, which is how the controller reconnects.
      expect(readPersisted(h, 'settings'), contains('tok-secret-123'));

      final saved = await c.saveJob(job.id);
      expect(saved.ok, isTrue, reason: saved.message);
      expect(h.platform.saveRequests.last['mime'], 'image/jpeg');
    });

    test('online auth failure is reported, retry requires consent, and a fixed token succeeds', () async {
      final server = await HostServer.start(token: 'right-token', maxUploadMb: 2);
      addTearDown(server.stop);
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.updateSettings(AppSettings(
        onlineEnabled: true,
        onlineEndpoint: server.baseUrl,
        onlineToken: 'wrong-token',
      ));
      final job = await stagedJob(h, 'sample.png', 'jpg', online: true);
      await c.enqueueJobs([job], onlineConsentGiven: true);
      final failed = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(failed.status, JobStatus.failed);
      expect(failed.errorCode, 'UNAUTHORIZED');
      expect(failed.errorMessage, isNotEmpty);
      expect(failed.online, isTrue);
      expect(Directory('${c.cacheDir}/henka/outputs/${job.id}').existsSync(), isFalse);
      expect(c.history.first.status, JobStatus.failed);
      expect(c.history.first.online, isTrue);

      await expectLater(c.retryJob(job.id), throwsA(isA<OnlineConsentException>()));
      await c.updateSettings(AppSettings(
        onlineEnabled: true,
        onlineEndpoint: server.baseUrl,
        onlineToken: 'right-token',
      ));
      await c.retryJob(job.id, onlineConsentGiven: true);
      final done = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(done.status, JobStatus.done, reason: '${done.errorCode}: ${done.errorMessage}');
      expect(File(done.outputPath!).existsSync(), isTrue);
    });

    test('turning online mode off while an online job is queued blocks it before upload', () async {
      final server = await HostServer.start(token: 'tok', maxUploadMb: 2);
      addTearDown(server.stop);
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.updateSettings(AppSettings(onlineEnabled: true, onlineEndpoint: server.baseUrl, onlineToken: 'tok'));
      h.platform.engineMode = EngineMode.hold;
      final blocker = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      final online = await stagedJob(h, 'sample.png', 'jpg', online: true);
      await c.enqueueJobs([blocker], onlineConsentGiven: false);
      await waitRunning(h, blocker.id);
      await waitUntil(() => h.platform.engineRuns[blocker.id] != null);
      await c.enqueueJobs([online], onlineConsentGiven: true);
      expect(online.status, JobStatus.queued);
      await c.updateSettings(AppSettings(onlineEnabled: false, onlineEndpoint: server.baseUrl, onlineToken: 'tok'));
      await h.platform.completeHeldEngine(blocker.id, success: true);
      await waitJobFinished(h, blocker.id);
      final onlineDone = await waitJobFinished(h, online.id);
      await waitIdle(h);
      expect(onlineDone.status, JobStatus.failed);
      expect(onlineDone.errorCode, 'ONLINE_DISABLED');
      expect(onlineDone.outputPath, isNull);
    });

    test('an online job can be cancelled while waiting for the server', () async {
      final arrived = Completer<void>();
      final release = Completer<void>();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await server.close(force: true);
      });
      server.listen((req) async {
        try {
          await req.drain<void>();
          if (!arrived.isCompleted) arrived.complete();
          await release.future;
        } catch (_) {}
        try {
          req.response.statusCode = 200;
          req.response.add(List<int>.filled(64, 0));
          await req.response.close();
        } catch (_) {}
      });
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.updateSettings(AppSettings(
        onlineEnabled: true,
        onlineEndpoint: 'http://127.0.0.1:${server.port}',
        onlineToken: '',
      ));
      final job = await stagedJob(h, 'sample.png', 'jpg', online: true);
      await c.enqueueJobs([job], onlineConsentGiven: true);
      await arrived.future.timeout(const Duration(seconds: 10));
      await waitUntil(() => job.stage == 'Server converting', reason: 'client to start waiting for the response');
      await c.cancelJob(job.id);
      final cancelled = await waitJobFinished(h, job.id, timeout: const Duration(seconds: 10));
      await waitIdle(h);
      expect(cancelled.status, JobStatus.cancelled);
      expect(cancelled.errorCode, 'CANCELLED');
      expect(Directory('${c.cacheDir}/henka/outputs/${job.id}').existsSync(), isFalse);
      expect(c.history.first.status, JobStatus.cancelled);
    });

    test('an online server returning junk for a JPG fails output validation', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((req) async {
        try {
          await req.drain<void>();
          final junk = utf8.encode('this is definitely not a jpeg file');
          req.response.statusCode = 200;
          req.response.headers.set('content-type', 'application/octet-stream');
          req.response.headers.set('x-henka-output-format', 'jpg');
          req.response.headers.set('x-henka-engine', 'online-rust');
          req.response.headers.set('x-henka-validation', 'self-reported success');
          req.response.contentLength = junk.length;
          req.response.add(junk);
          await req.response.close();
        } catch (_) {}
      });
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      await c.updateSettings(AppSettings(
        onlineEnabled: true,
        onlineEndpoint: 'http://127.0.0.1:${server.port}',
        onlineToken: '',
      ));
      final job = await stagedJob(h, 'sample.png', 'jpg', online: true);
      await c.enqueueJobs([job], onlineConsentGiven: true);
      final failed = await waitJobFinished(h, job.id);
      await waitIdle(h);
      expect(failed.status, JobStatus.failed);
      expect(failed.errorCode, 'VALIDATION_FAILED');
      expect(failed.outputPath, isNull);
      expect(failed.validation, isNull);
      // The junk download is not left behind in the cache.
      expect(Directory('${c.cacheDir}/henka/outputs/${job.id}').existsSync(), isFalse);
      expect(c.history.first.status, JobStatus.failed);
    });
  });

  group('history and cache cleanup', () {
    test('purge, clear-finished and clear-history delete only Henka cache data', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final keepOutside = File('${h.tempRoot.path}/outside.txt')..writeAsStringSync('user data');
      final outsideInCache = File('${c.cacheDir}/other-app-file.txt')..writeAsStringSync('not ours');

      final doneJob = await stagedJob(h, 'sample.png', 'jpg');
      await c.enqueueJobs([doneJob]);
      final done = await waitJobFinished(h, doneJob.id);
      await waitIdle(h);
      final doneOutput = File(done.outputPath!);
      expect(doneOutput.existsSync(), isTrue);

      // Purge refuses while a conversion is active.
      h.platform.engineMode = EngineMode.hold;
      final active = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([active]);
      await waitRunning(h, active.id);
      await waitUntil(() => h.platform.engineRuns[active.id] != null);
      await expectLater(c.purgeTemporaryFiles(), throwsA(isA<StateError>()));
      await c.cancelJob(active.id);
      await waitJobFinished(h, active.id);
      await waitIdle(h);
      expect(active.status, JobStatus.cancelled);
      expect(c.history.map((r) => r.id), containsAll([doneJob.id, active.id]));

      // Purge clears cached outputs, staged files and work dirs but keeps history records.
      await c.purgeTemporaryFiles();
      expect(doneOutput.existsSync(), isFalse);
      expect(c.history.length, 2);
      expect(c.history.every((r) => r.outputPath == null), isTrue);
      expect(Directory('${c.cacheDir}/henka/outputs').existsSync(), isFalse);
      expect(Directory('${c.cacheDir}/henka/inputs').existsSync(), isFalse);
      expect(Directory('${c.cacheDir}/henka/work').existsSync(), isFalse);
      expect(keepOutside.existsSync(), isTrue);
      expect(outsideInCache.existsSync(), isTrue, reason: 'cleanup must stay inside Henka\'s own cache');
      expect(c.queue, isEmpty);

      // Old history records can no longer be saved.
      final stale = await c.saveJob(doneJob.id);
      expect(stale.ok, isFalse);
      expect(stale.message, contains('no longer available'));

      // clearHistory removes the records.
      await c.clearHistory();
      expect(c.history, isEmpty);
      expect(File('${h.platform.filesDir}/henka/history.json').existsSync(), isTrue);
    });

    test('clearFinishedQueue empties finished jobs, cleans staged inputs, and leaves history outputs intact', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      final doneJob = await stagedJob(h, 'sample.png', 'jpg');
      await c.enqueueJobs([doneJob]);
      final done = await waitJobFinished(h, doneJob.id);
      await waitIdle(h);
      final doneOutput = File(done.outputPath!);

      final failedJob = await stagedJob(h, 'corrupt.zip', 'tar');
      final failedStaged = failedJob.stagedInputPath!;
      await c.enqueueJobs([failedJob]);
      final failed = await waitJobFinished(h, failedJob.id);
      await waitIdle(h);
      expect(failed.status, JobStatus.failed);
      expect(File(failedStaged).existsSync(), isTrue, reason: 'failed job keeps staged input for retry');

      await c.clearFinishedQueue();
      expect(c.queue, isEmpty);
      expect(c.jobById(failedJob.id), isNull);
      expect(c.jobById(doneJob.id), isNull);
      expect(File(failedStaged).existsSync(), isFalse);
      expect(doneOutput.existsSync(), isTrue, reason: 'completed output stays available in History');
      expect(c.history.map((r) => r.id), containsAll([doneJob.id, failedJob.id]));

      // History still lets the completed output be saved after it left the queue.
      final saved = await c.saveJob(doneJob.id);
      expect(saved.ok, isTrue, reason: saved.message);

      // Removing a single done job from the queue also keeps its output for History.
      final second = await stagedJob(h, 'sample.png', 'jpg');
      await c.enqueueJobs([second]);
      final secondDone = await waitJobFinished(h, second.id);
      await waitIdle(h);
      await c.removeQueuedJob(second.id);
      expect(c.jobById(second.id), isNull);
      expect(File(secondDone.outputPath!).existsSync(), isTrue);

      await c.clearHistory();
      expect(c.history, isEmpty);
      expect(doneOutput.existsSync(), isFalse);
      expect(File(secondDone.outputPath!).existsSync(), isFalse);
      expect(c.queue, isEmpty);
    });

    test('removeQueuedJob keeps running jobs and refuses to delete non-cache paths', () async {
      final h = await makeController();
      addTearDown(h.dispose);
      final c = h.controller;
      h.platform.engineMode = EngineMode.hold;
      final job = await stagedJob(h, 'sample.png', 'webp', settings: const ConvertSettings(lossless: false));
      await c.enqueueJobs([job]);
      await waitRunning(h, job.id);
      await waitUntil(() => h.platform.engineRuns[job.id] != null);
      await c.removeQueuedJob(job.id);
      expect(c.jobById(job.id), isNotNull, reason: 'running jobs cannot be removed');
      await h.platform.completeHeldEngine(job.id, success: true);
      await waitJobFinished(h, job.id);
      await waitIdle(h);

      // A malicious/broken path outside the cache is never deleted by history cleanup.
      final outside = File('${h.tempRoot.path}/important.txt')..writeAsStringSync('keep');
      final record = c.history.first;
      record.outputPath = outside.path;
      await c.clearHistory();
      expect(outside.existsSync(), isTrue);
    });
  });

  group('conversion presets', () {
    test('presets validate, replace by name, apply to settings and survive a restart', () async {
      final root = makeTempDir('henka_presets_');
      addTearDown(() => deleteTempDir(root));
      final h = await makeController(rootPath: root.path);
      final c = h.controller;

      await expectLater(
        c.savePreset(name: '   ', targetFormat: 'jpg', options: const ConvertSettings()),
        throwsA(isA<FormatException>()),
      );
      await expectLater(
        c.savePreset(name: 'Extract', targetFormat: 'extract', options: const ConvertSettings()),
        throwsA(isA<FormatException>()),
      );

      final small = await c.savePreset(
        name: 'Small for sharing',
        targetFormat: 'jpg',
        options: const ConvertSettings(quality: 72, maxWidth: 1280, maxHeight: 1280),
      );
      expect(c.presetsFor('jpg').single.name, 'Small for sharing');
      expect(c.presetsFor('png'), isEmpty);
      expect(small.maxEdge, 1280);
      expect(small.quality, 72);

      // Saving again with the same name replaces the existing preset instead of duplicating it.
      final replaced = await c.savePreset(
        name: 'small for sharing',
        targetFormat: 'jpg',
        options: const ConvertSettings(quality: 60, maxWidth: 800, maxHeight: 800),
      );
      expect(replaced.id, small.id);
      expect(c.presetsFor('jpg').length, 1);
      expect(c.presetsFor('jpg').single.quality, 60);

      final audio = await c.savePreset(
        name: 'Podcast',
        targetFormat: 'mp3',
        options: const ConvertSettings(bitrateKbps: 128),
      );
      expect(audio.bitrateKbps, 128);

      final applied = const ConvertSettings().withPreset(c.presetsFor('jpg').single);
      expect(applied.quality, 60);
      expect(applied.maxWidth, 800);
      expect(applied.maxHeight, 800);

      // Reload from disk before disposing the first controller.
      final second = await makeController(rootPath: root.path);
      addTearDown(second.dispose);
      expect(second.controller.presetsFor('jpg').single.name, 'small for sharing');
      expect(second.controller.presetsFor('mp3').single.bitrateKbps, 128);

      await second.controller.deletePreset(audio.id);
      expect(second.controller.presetsFor('mp3'), isEmpty);
      expect(second.controller.presetsFor('jpg').length, 1);
      h.dispose();
    });
  });
}

/// Local convenience for constructing byte lists in tests without importing typed_data in every file.
Uint8List bytesOf(String text) => Uint8List.fromList(utf8.encode(text));
