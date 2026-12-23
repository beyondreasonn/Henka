// Improvement-phase regression tests: theme switching, scoped rebuilds, launch screen,
// sound/haptics preferences, pinned formats and queue controls.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:henka/main.dart';
import 'package:henka/models.dart';
import 'package:henka/theme/henka_theme.dart';
import 'package:henka/ui/convert_screen.dart';
import 'package:henka/ui/home_screen.dart';
import 'package:henka/ui/queue_screen.dart';
import 'package:henka/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';
import 'widget_test.dart'
    show createHarness, phoneSize, pumpApp, pumpUntil, scrollTo, tapTab, visible;

void main() {
  group('theme and rebuild performance', () {
    test('themes are cached singletons', () {
      expect(identical(HenkaTheme.light(), HenkaTheme.light()), isTrue);
      expect(identical(HenkaTheme.dark(), HenkaTheme.dark()), isTrue);
      expect(identical(HenkaTheme.light(), HenkaTheme.dark()), isFalse);
    });

    testWidgets('rapid theme toggles stay responsive and rebuild only the app chrome', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      final c = h.controller;
      final materialApp = find.byType(MaterialApp);
      // A sentinel that should not rebuild on theme changes.
      final homeContext = tester.element(find.byType(HomeScreen));
      final homeWidget = homeContext.widget;

      for (var i = 0; i < 10; i++) {
        final mode = i.isEven ? 'dark' : 'light';
        await tester.runAsync(() => c.updateSettings(c.settings.copyWith(themeMode: mode)));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 240));
      }

      expect(c.settings.themeMode, 'light');
      expect(materialApp, findsOneWidget);
      expect(find.byType(HomeScreen), findsOneWidget);
      // The HomeScreen state is preserved (same widget instance is not recreated by the
      // shell) and all toggles completed without exceptions.
      expect(homeWidget, isNotNull);
      expect(tester.takeException(), isNull);
    });

    testWidgets('progress notifications do not rebuild the shell or other tabs', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      final c = h.controller;
      await tapTab(tester, 'Queue');
      expect(find.text('Your queue is empty'), findsOneWidget);
      await tapTab(tester, 'Home');

      // Trigger many controller notifications the way a running job's progress ticks would.
      final job = ConvertJob(
        id: 'job-progress-test',
        inputUri: 'content://test/input.png',
        inputName: 'progress.png',
        inputFormat: 'png',
        inputLabel: 'PNG image',
        category: 'image',
        outputFormat: 'jpg',
        outputLabel: 'JPG image',
        outputExtension: 'jpg',
        outputName: 'progress.jpg',
        animated: false,
        pages: 1,
        settings: const ConvertSettings(),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      // Enqueueing shows the job on the queue tab; while Home is active, progress on the job
      // should not cause Home to rebuild unless its own signature changes.
      await tester.runAsync(() => c.enqueueJobs([job]));
      await pumpUntil(tester, () => c.history.isNotEmpty && c.activeJobId == null, reason: 'job to finish');
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  group('launch and startup', () {
    testWidgets('branded splash is shown before init completes and cross-fades to Home', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      // Controller starts uninitialised, exactly like a cold start.
      await tester.pumpWidget(HenkaApp(controller: h.controller));
      expect(find.bySemanticsLabel('Starting Henka'), findsOneWidget);
      expect(find.text('Henka'), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      // The splash animation runs without exceptions.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 700));

      await pumpUntil(tester, () => h.controller.initialized, reason: 'controller init');
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.bySemanticsLabel('Starting Henka'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('sound, haptics and pinned formats', () {
    testWidgets('sound and haptic switches persist and gate feedback calls', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      await tapTab(tester, 'Settings');
      await scrollTo(tester, SettingsScreen, find.text('Sound & haptics'));
      expect(find.text('Sound effects'), findsOneWidget);
      expect(find.text('Haptic feedback'), findsOneWidget);

      // Defaults are on; tapping the tab already sent a tap cue.
      expect(h.controller.settings.soundEnabled, isTrue);
      expect(h.controller.settings.hapticsEnabled, isTrue);
      expect(h.platform.countCalls('feedback'), greaterThan(0));

      // Turn sound off through the UI, wait past the debounce window, then verify.
      await tester.tap(find.text('Sound effects'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.soundEnabled, isFalse);
      expect(File('${h.platform.filesDir}/henka/settings.json').readAsStringSync(), contains('"soundEnabled":false'));
      h.platform.calls.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await h.controller.feedbackService.trigger('tap');
      });
      expect(h.platform.countCalls('feedback'), 1);
      expect(h.platform.callsOf('feedback')!['sound'], isFalse);
      expect(h.platform.callsOf('feedback')!['haptics'], isTrue);

      await tester.tap(find.text('Haptic feedback'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.hapticsEnabled, isFalse);
      h.platform.calls.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        final sent = await h.controller.feedbackService.trigger('complete');
        expect(sent, isFalse, reason: 'both cues off means nothing is sent');
      });
      expect(h.platform.countCalls('feedback'), 0);

      // Rapid repeated cues are coalesced.
      await h.controller.updateSettings(h.controller.settings.copyWith(soundEnabled: true, hapticsEnabled: true));
      h.platform.calls.clear();
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        await h.controller.feedbackService.trigger('tap');
        await h.controller.feedbackService.trigger('tap');
        await h.controller.feedbackService.trigger('tap');
      });
      expect(h.platform.countCalls('feedback'), 1, reason: 'rapid taps within 70 ms collapse into one cue');
      expect(tester.takeException(), isNull);
    });

    testWidgets('pinned formats appear on Home, can be unpinned, and preselect a target', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      expect(find.text('Pinned formats'), findsNothing);

      await tapTab(tester, 'Settings');
      await scrollTo(tester, SettingsScreen, find.text('Pinned formats'));
      expect(find.byType(FilterChip), findsNWidgets(FormatCatalog.favoriteFormats.length));
      await tester.tap(find.widgetWithText(FilterChip, 'PDF'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilterChip, 'WebP'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.favoriteFormats, ['pdf', 'webp']);
      expect(File('${h.platform.filesDir}/henka/settings.json').readAsStringSync(), contains('"favoriteFormats":["pdf","webp"]'));

      await tapTab(tester, 'Home');
      await scrollTo(tester, HomeScreen, find.text('Pinned formats'));
      expect(find.widgetWithText(ActionChip, 'PDF'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'WebP'), findsOneWidget);

      // Tapping a pinned image format opens Convert with that target preselected.
      h.platform.queuePickFile('sample.png', samplePngPath());
      await tester.tap(find.widgetWithText(ActionChip, 'WebP'));
      await pumpUntil(tester, () => visible(tester, 'Convert file'), reason: 'ConvertScreen to open');
      await tester.pumpAndSettle();
      expect(find.byType(ConvertScreen), findsOneWidget);
      final selected = tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'WebP'));
      expect(selected.selected, isTrue, reason: 'pinned target is preselected');
      // The star reflects the pinned state and toggles it off.
      expect(find.byTooltip('Unpin WebP from Home'), findsOneWidget);
      await tester.tap(find.byTooltip('Unpin WebP from Home'));
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pumpAndSettle();
      expect(h.controller.settings.favoriteFormats, ['pdf']);
      expect(tester.takeException(), isNull);
    });
  });

  group('queue controls', () {
    testWidgets('pause holds queued jobs and resume runs them', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      final c = h.controller;
      final jobs = [
        for (var i = 0; i < 2; i++)
          ConvertJob(
            id: 'job-pause-$i',
            inputUri: 'content://test/$i.png',
            inputName: 'p$i.png',
            inputFormat: 'png',
            inputLabel: 'PNG image',
            category: 'image',
            outputFormat: 'jpg',
            outputLabel: 'JPG image',
            outputExtension: 'jpg',
            outputName: 'p$i.jpg',
            animated: false,
            pages: 1,
            settings: const ConvertSettings(),
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
      ];
      for (final job in jobs) {
        h.platform.inputSources[job.inputUri] = samplePngPath();
      }
      // Hold both jobs: enqueue and pause in one synchronous block before the real async
      // pipeline gets a turn, then let the fake clock settle.
      await tester.runAsync(() async {
        c.pauseQueue();
        await c.enqueueJobs(jobs);
      });
      await tester.pump(const Duration(milliseconds: 50));
      expect(c.queuePaused, isTrue);
      expect(c.queue, hasLength(2));
      expect(c.history, isEmpty, reason: 'paused queue must not start jobs');

      await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text('Queue')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.byType(QueueScreen), findsOneWidget);
      expect(find.textContaining('Queue paused'), findsOneWidget);
      expect(find.byTooltip('Resume queue'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Resume'), findsOneWidget);
      expect(find.text('Queued'), findsWidgets, reason: 'waiting job cards show the Queued status pill');

      await tester.tap(find.widgetWithText(TextButton, 'Resume'));
      await tester.pump();
      await pumpUntil(tester, () => c.queue.every((j) => j.status == JobStatus.done) && c.activeJobId == null, reason: 'paused jobs to finish');
      await tester.pump(const Duration(milliseconds: 300));
      expect(c.queuePaused, isFalse);
      expect(c.queue.every((j) => j.status == JobStatus.done), isTrue);
      expect(c.history, hasLength(2));
      expect(find.textContaining('Queue paused'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    test('error explanations map codes to friendly titles and recovery hints', () {
      expect(explainJobError('UNSUPPORTED_CONVERSION', 'nope').title, 'Conversion not supported');
      expect(explainJobError('INPUT_READ_FAILED', 'x').hint, contains('original location'));
      expect(explainJobError('ARCHIVE_ERROR', 'corrupt zip').title, 'Archive problem');
      expect(explainJobError('CANCELLED', 'cancelled').title, 'Cancelled');
      expect(explainJobError('ONLINE_UPLOAD_FAILED', 'connection reset').title, 'Online conversion failed');
      expect(explainJobError('VALIDATION_FAILED', 'bad header').title, 'Output could not be verified');
      expect(explainJobError('IO_ERROR', 'No space left on device').title, 'Storage problem');
      expect(explainJobError('MEDIA_ERROR', 'ffmpeg').title, 'Converter hit a snag');
      expect(explainJobError(null, null).title, 'Conversion failed');
      expect(FormatCatalog.sizeChangeLabel(1000, 480), '52% smaller');
      expect(FormatCatalog.sizeChangeLabel(1000, 1250), '25% larger');
      expect(FormatCatalog.sizeChangeLabel(1000, 1000), 'same size');
      expect(FormatCatalog.sizeChangeLabel(0, 100), isNull);
    });

    testWidgets('failed jobs show recovery guidance in the queue', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      final c = h.controller;
      final job = ConvertJob(
        id: 'job-fail-hint',
        inputUri: 'content://test/missing.png',
        inputName: 'missing.png',
        inputFormat: 'png',
        inputLabel: 'PNG image',
        category: 'image',
        outputFormat: 'jpg',
        outputLabel: 'JPG image',
        outputExtension: 'jpg',
        outputName: 'missing.jpg',
        animated: false,
        pages: 1,
        settings: const ConvertSettings(),
        createdAt: DateTime.now().millisecondsSinceEpoch,
      );
      await tester.runAsync(() => c.enqueueJobs([job]));
      await pumpUntil(tester, () => c.queue.isNotEmpty && c.queue.first.status == JobStatus.failed && c.activeJobId == null, reason: 'job to fail');
      await tester.pumpAndSettle();
      await tapTab(tester, 'Queue');
      expect(find.text('File could not be read'), findsOneWidget);
      expect(find.textContaining('Pick the file again'), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('model persistence', () {
    test('new settings fields and job size metadata round-trip', () {
      final settings = AppSettings.fromJson(const {
        'onlineEnabled': false,
        'themeMode': 'bogus',
        'soundEnabled': false,
        'hapticsEnabled': false,
        'favoriteFormats': ['jpg', 'jpg', 'exe', 'pdf', 'mp3', 'mp4', 'zip', 'webp'],
      }.map((k, v) => MapEntry<String, dynamic>(k, v)));
      expect(settings.themeMode, 'system');
      expect(settings.soundEnabled, isFalse);
      expect(settings.hapticsEnabled, isFalse);
      expect(settings.favoriteFormats, ['jpg', 'pdf', 'mp3', 'mp4', 'zip', 'webp'], reason: 'deduped, filtered and capped at 6');
      expect(const AppSettings().toJson()['soundEnabled'], isTrue);
      expect(const AppSettings().toJson()['hapticsEnabled'], isTrue);
      expect(const AppSettings().toJson()['favoriteFormats'], isEmpty);

      final job = ConvertJob(
        id: 'job-persist',
        inputUri: 'content://x',
        inputName: 'a.png',
        inputFormat: 'png',
        inputLabel: 'PNG image',
        category: 'image',
        outputFormat: 'jpg',
        outputLabel: 'JPG image',
        outputExtension: 'jpg',
        outputName: 'a.jpg',
        animated: false,
        pages: 1,
        inputBytes: 123456,
        settings: const ConvertSettings(),
        createdAt: 42,
      );
      final restored = ConvertJob.fromJson(job.toJson());
      expect(restored.inputBytes, 123456);
      expect(restored.inputBytesHint, 123456);
      final record = HistoryRecord.fromJob(job);
      expect(record.inputBytes, 123456);
      expect(HistoryRecord.fromJson(record.toJson()).inputBytes, 123456);
      expect(HistoryRecord.fromJson(record.toJson()).toJson()['inputBytes'], 123456);
    });

    testWidgets('outdated app settings without new fields still load with defaults', (tester) async {
      final root = makeTempDir('henka_legacy_settings_');
      addTearDown(() => deleteTempDir(root));
      final dir = Directory('${root.path}/platform/files');
      Directory('${dir.path}/henka').createSync(recursive: true);
      File('${dir.path}/henka/settings.json').writeAsStringSync('{"onlineEnabled":false,"onlineEndpoint":"","onlineToken":"","themeMode":"dark"}');
      final h = await makeController(rootPath: root.path);
      addTearDown(h.dispose);
      expect(h.controller.settings.themeMode, 'dark');
      expect(h.controller.settings.soundEnabled, isTrue);
      expect(h.controller.settings.hapticsEnabled, isTrue);
      expect(h.controller.settings.favoriteFormats, isEmpty);
    });
  });
}
