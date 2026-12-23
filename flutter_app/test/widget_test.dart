// Widget tests for Henka's four-tab shell and conversion flows.
//
// These pump the real widget tree with a controller wired to the real Rust core over FFI
// and a fake platform channel. Real on-device conversions run for actual Rust jobs; the
// online flow talks to a real henka-server binary over loopback.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:henka/core/rust_core.dart';
import 'package:henka/main.dart';
import 'package:henka/models.dart';
import 'package:henka/ui/batch_screen.dart';
import 'package:henka/ui/convert_screen.dart';
import 'package:henka/ui/history_screen.dart';
import 'package:henka/ui/home_screen.dart';
import 'package:henka/ui/queue_screen.dart';
import 'package:henka/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';

const Size phoneSize = Size(400, 800);
const Size tabletSize = Size(1000, 1400);

/// Pumps frames, fake timers and real async work until [predicate] holds.
///
/// Widget tests run in fake async, while Rust FFI isolates and the local HTTP server need
/// the real event loop. `runAsync` gives real I/O a slice of time, then `pump` advances
/// controller polling timers and rebuilds the tree.
Future<void> pumpUntil(
  WidgetTester tester,
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 20),
  String? reason,
  bool Function()? failFast,
  String? failMessage,
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (failFast != null && failFast()) {
      fail(failMessage ?? 'pumpUntil failed early${reason == null ? '' : ': $reason'}');
    }
    if (DateTime.now().isAfter(deadline)) {
      fail('pumpUntil timed out${reason == null ? '' : ': $reason'}');
    }
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 15)));
    await tester.pump(const Duration(milliseconds: 30));
  }
  await tester.pump();
}

bool visible(WidgetTester tester, String text) => find.text(text).evaluate().isNotEmpty;

Future<void> pumpApp(
  WidgetTester tester, {
  required ControllerHarness harness,
}) async {
  await tester.pumpWidget(HenkaApp(controller: harness.controller));
  await pumpUntil(tester, () => harness.controller.initialized, reason: 'controller init');
  await tester.pumpAndSettle();
}

Future<ControllerHarness> createHarness(WidgetTester tester, {Size size = phoneSize}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final harness = (await tester.runAsync<ControllerHarness>(() => makeController(init: false)))!;
  addTearDown(harness.dispose);
  return harness;
}

Finder onlineSwitch() => find.descendant(
      of: find.ancestor(of: find.text('Process online'), matching: find.byType(Row)).first,
      matching: find.byType(Switch),
    );

Future<void> tapTab(WidgetTester tester, String label) async {
  await tester.tap(find.descendant(of: find.byType(NavigationBar), matching: find.text(label)));
  await tester.pumpAndSettle();
}

Finder scrollableOf(Type screenType) =>
    find.descendant(of: find.byType(screenType), matching: find.byType(Scrollable)).first;

Future<void> tapHomeCategory(WidgetTester tester, String title) async {
  await scrollTo(tester, HomeScreen, find.text(title));
  await tester.tap(find.text(title));
}

Future<void> scrollTo(WidgetTester tester, Type screenType, Finder target, {double delta = 260}) async {
  await tester.scrollUntilVisible(
    target,
    delta,
    scrollable: scrollableOf(screenType),
    maxScrolls: 30,
  );
  await tester.pumpAndSettle();
}

void main() {
  group('shell and navigation', () {
    testWidgets('phone layout shows home categories and switches between all four tabs', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);

      // Home.
      expect(find.text('henka'), findsOneWidget);
      expect(find.text('0.1.0 · Ready'), findsOneWidget);
      expect(find.text('Convert by type'), findsOneWidget);
      expect(find.text('Supported pairs only'), findsOneWidget);
      await scrollTo(tester, HomeScreen, find.text('Images'));
      for (final category in FormatCatalog.categories) {
        expect(find.text(category.title), findsOneWidget, reason: 'category ${category.title}');
      }
      expect(find.text('Choose a file'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byType(NavigationDestination), findsNWidgets(4));
      expect(find.text('Recent'), findsNothing);

      // Queue tab: empty state.
      await tapTab(tester, 'Queue');
      expect(find.byType(QueueScreen), findsOneWidget);
      expect(find.text('Your queue is empty'), findsOneWidget);

      // History tab: empty state.
      await tapTab(tester, 'History');
      expect(find.byType(HistoryScreen), findsOneWidget);
      expect(find.text('No history yet'), findsOneWidget);

      // Settings tab: privacy and version info.
      await tapTab(tester, 'Settings');
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.text('Privacy & storage'), findsOneWidget);
      expect(find.text('Online processing'), findsOneWidget);
      expect(find.text('Version 0.1.0 · build 1'), findsOneWidget);
      expect(find.text('0.1.0 (build 1)'), findsNothing, reason: 'About card is further down the lazy list');
      await scrollTo(tester, SettingsScreen, find.text('Purge temporary files'));
      expect(find.text('Purge temporary files'), findsOneWidget);
      expect(find.text('Enable online processing'), findsOneWidget);
      await scrollTo(tester, SettingsScreen, find.text('About Henka'));
      expect(find.text('0.1.0 (build 1)'), findsOneWidget);
      expect(find.text('On-device by default'), findsOneWidget);
      expect(find.text('Open-source licenses'), findsOneWidget);

      // Back Home.
      await tapTab(tester, 'Home');
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text('Images'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('tablet layout renders the category grid at four columns without overflow', (tester) async {
      final h = await createHarness(tester, size: tabletSize);
      await pumpApp(tester, harness: h);

      expect(find.text('Convert by type'), findsOneWidget);
      final grid = tester.widget<GridView>(find.byType(GridView));
      final delegate = grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
      expect(delegate.crossAxisCount, 4, reason: 'wide screens use four category columns');

      await tapTab(tester, 'Settings');
      expect(find.text('Privacy & storage'), findsOneWidget);
      await tapTab(tester, 'Queue');
      expect(find.text('Your queue is empty'), findsOneWidget);
      await tapTab(tester, 'History');
      expect(find.text('No history yet'), findsOneWidget);
      await tapTab(tester, 'Home');
      expect(tester.takeException(), isNull);
    });

    testWidgets('home reflects core unavailability honestly', (tester) async {
      tester.view.physicalSize = phoneSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      // Simulate a missing libhenka_core.so before HenkaApp initializes.
      final h = (await tester.runAsync<ControllerHarness>(
        () => makeController(init: false, coreOverride: RustCore(libraryPath: '/nonexistent/libhenka_core.so')),
      ))!;
      addTearDown(h.dispose);
      await pumpApp(tester, harness: h);
      expect(find.text('Converter unavailable'), findsOneWidget);
      expect(find.text('0.1.0 · Ready'), findsNothing);
      expect(h.controller.coreUnavailableReason, isNotEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('settings', () {
    testWidgets('online endpoint validation, saving and theme switching work from the UI', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      await tapTab(tester, 'Settings');

      // Invalid HTTP endpoint is rejected with an inline error and a snackbar.
      await scrollTo(tester, SettingsScreen, find.text('Enable online processing'));
      await tester.tap(find.text('Enable online processing'));
      await tester.pump();
      await scrollTo(tester, SettingsScreen, find.widgetWithText(TextField, 'Server endpoint (HTTPS)'));
      await tester.enterText(find.widgetWithText(TextField, 'Server endpoint (HTTPS)'), 'http://example.com');
      await tester.pump();
      expect(find.text('Online endpoints must use HTTPS.'), findsWidgets);
      await scrollTo(tester, SettingsScreen, find.text('Save online settings'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save online settings'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(SnackBar), matching: find.text('Online endpoints must use HTTPS.')),
        findsOneWidget,
      );
      expect(h.controller.settings.onlineEnabled, isFalse);
      expect(File('${h.platform.filesDir}/henka/settings.json').existsSync(), isFalse);

      // Credentials in a URL are refused too.
      await scrollTo(tester, SettingsScreen, find.widgetWithText(TextField, 'Server endpoint (HTTPS)'));
      await tester.enterText(find.widgetWithText(TextField, 'Server endpoint (HTTPS)'), 'https://user:pass@example.com');
      await tester.pump();
      await scrollTo(tester, SettingsScreen, find.text('Save online settings'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save online settings'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: find.byType(SnackBar), matching: find.textContaining('credentials')),
        findsOneWidget,
      );
      expect(h.controller.settings.onlineEnabled, isFalse);

      // Valid HTTPS endpoint and token save and persist.
      await scrollTo(tester, SettingsScreen, find.widgetWithText(TextField, 'Server endpoint (HTTPS)'));
      await tester.enterText(find.widgetWithText(TextField, 'Server endpoint (HTTPS)'), 'https://convert.example.com/henka');
      await tester.enterText(find.widgetWithText(TextField, 'Access token (optional)'), 'widget-token-1');
      await tester.pump();
      await scrollTo(tester, SettingsScreen, find.text('Save online settings'));
      await tester.tap(find.widgetWithText(FilledButton, 'Save online settings'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.onlineEnabled, isTrue);
      expect(h.controller.settings.onlineEndpoint, 'https://convert.example.com/henka');
      expect(h.controller.settings.onlineToken, 'widget-token-1');
      final persisted = File('${h.platform.filesDir}/henka/settings.json').readAsStringSync();
      expect(persisted, contains('https://convert.example.com/henka'));
      expect(persisted, contains('widget-token-1'));
      expect(
        find.descendant(of: find.byType(SnackBar), matching: find.textContaining('Online processing enabled')),
        findsOneWidget,
      );

      // Appearance switch persists.
      await scrollTo(tester, SettingsScreen, find.text('Appearance'));
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(h.controller.settings.themeMode, 'dark');
      expect(File('${h.platform.filesDir}/henka/settings.json').readAsStringSync(), contains('"themeMode":"dark"'));

      expect(tester.takeException(), isNull);
    });

    testWidgets('purge temporary files confirms, clears cached outputs and keeps history', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      final c = h.controller;
      final job = (await tester.runAsync<ConvertJob>(
        () => makeJob(core: h.core, inputPath: samplePngPath(), outputFormat: 'jpg'),
      ))!;
      final staging = Directory('${c.cacheDir}/henka/inputs')..createSync(recursive: true);
      final staged = File('${staging.path}/staged.png')..writeAsBytesSync(File(samplePngPath()).readAsBytesSync());
      job.stagedInputPath = staged.path;
      h.platform.inputSources[job.inputUri] = samplePngPath();
      await tester.runAsync(() => c.enqueueJobs([job]));
      await pumpUntil(
        tester,
        () => c.history.isNotEmpty && c.activeJobId == null,
        reason: 'job to finish',
      );
      final output = File(c.history.first.outputPath!);
      expect(output.existsSync(), isTrue);

      await tapTab(tester, 'Settings');
      await scrollTo(tester, SettingsScreen, find.text('Purge temporary files'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Purge temporary files'));
      await tester.pumpAndSettle();
      expect(find.text('Purge temporary files?'), findsOneWidget);
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Purge temporary files')));
      await tester.pumpAndSettle();
      expect(output.existsSync(), isFalse);
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Temporary files cleared.')), findsOneWidget);
      expect(c.history, hasLength(1));
      expect(c.history.first.outputPath, isNull);

      // History now shows the record without Save/Share/Open buttons.
      await tapTab(tester, 'History');
      expect(find.text('1 record'), findsOneWidget);
      expect(find.text('sample.jpg'), findsWidgets);
      expect(find.text('Save'), findsNothing);
      expect(find.text('Temporary output was cleared. Convert again to save or share it.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('convert flow', () {
    testWidgets('picking an image, converting with Rust, and saving from History works end to end', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      h.platform.queuePickFile('sample.png', samplePngPath());

      // Category tap launches the picker with the matching MIME filter.
      await tapHomeCategory(tester, 'Images');
      await pumpUntil(tester, () => visible(tester, 'Convert file'), reason: 'ConvertScreen to open');
      final pickCall = h.platform.callsOf('pickFiles')!;
      expect(pickCall['mimes'], ['image/*']);

      await tester.pumpAndSettle();
      expect(find.byType(ConvertScreen), findsOneWidget);
      expect(find.text('sample.png'), findsOneWidget);
      expect(find.text('Convert to'), findsOneWidget);
      // Default target for PNG is JPG, offered by Rust.
      expect(find.widgetWithText(ChoiceChip, 'JPG'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'PNG'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'WebP'), findsOneWidget);
      expect(find.text('Convert on device'), findsOneWidget);
      expect(find.text('Process online'), findsNothing, reason: 'online switch only appears when enabled in Settings');

      // The name field lets the user rename the output; missing extension is appended.
      await scrollTo(tester, ConvertScreen, find.byType(TextField));
      final nameField = find.byType(TextField);
      expect(tester.widget<TextField>(nameField).controller!.text, 'sample.jpg', reason: 'suggested output name');
      await tester.enterText(nameField, 'holiday photo');
      await tester.pump();
      expect(tester.widget<TextField>(nameField).controller!.text, 'holiday photo');

      await tester.tap(find.text('Convert on device'));
      await pumpUntil(
        tester,
        () {
          final job = h.controller.queue.isEmpty ? null : h.controller.queue.first;
          return job != null && JobStatus.isFinished(job.status) && h.controller.activeJobId == null;
        },
        reason: 'Rust conversion to finish',
      );
      await tester.pumpAndSettle();

      // Lands on the Queue tab with a verified, saved-ready job.
      final job = h.controller.queue.single;
      expect(find.byType(QueueScreen), findsOneWidget);
      expect(find.text('Done'), findsOneWidget);
      expect(job.outputName, 'holiday photo.jpg');
      expect(job.engine, 'rust');
      expect(job.validation, isNotEmpty);
      expect(File(job.outputPath!).readAsBytesSync().sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      expect(find.textContaining('holiday photo.jpg'), findsWidgets);
      expect(find.text('· On device'), findsOneWidget, reason: 'queue card shows where the conversion ran');

      // History keeps the record with validation details; Save/Share/Open are available.
      await tapTab(tester, 'History');
      expect(find.text('1 record'), findsOneWidget);
      expect(find.text('Save'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Save'));
      await pumpUntil(tester, () => h.platform.saveRequests.isNotEmpty);
      await tester.pumpAndSettle();
      expect(h.platform.saveRequests.last['suggestedName'], 'holiday photo.jpg');
      expect(find.descendant(of: find.byType(SnackBar), matching: find.text('Saved as holiday photo.jpg')), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(h.controller.history.first.savedUri, startsWith('content://henka.saved/'));
      expect(h.controller.history.first.validation, isNotEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('unsupported files are explained honestly and staged copies are discarded on back', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      h.platform.queuePickFile('truncated.zip', fixturePath('truncated.zip'));

      await tapHomeCategory(tester, 'Archives');
      await pumpUntil(tester, () => visible(tester, 'Convert file'), reason: 'ConvertScreen to open');
      await tester.pumpAndSettle();

      expect(find.text('truncated.zip'), findsOneWidget);
      expect(find.text('Unsupported'), findsOneWidget);
      expect(find.text('Choose a different file'), findsOneWidget);
      expect(find.text('Convert on device'), findsNothing, reason: 'no conversion is offered for unsupported input');
      expect(find.text('Supported pairs only'), findsNothing);
      // No target chips are shown.
      expect(find.byType(ChoiceChip), findsNothing);

      await tester.tap(find.widgetWithText(OutlinedButton, 'Choose a different file'));
      await tester.pumpAndSettle();
      expect(find.byType(ConvertScreen), findsNothing);
      expect(find.text('Convert by type'), findsOneWidget);
      final inputsDir = Directory('${h.controller.cacheDir}/henka/inputs');
      expect(inputsDir.existsSync() ? inputsDir.listSync() : const [], isEmpty,
          reason: 'backing out must remove the staged cache copy');
      expect(h.controller.queue, isEmpty);
      expect(tester.takeException(), isNull);
    });

    testWidgets('batch flow converts two picked images sequentially with shared targets', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      h.platform.queuePickFile('sample.png', samplePngPath());
      h.platform.queuePickFile('sample.jpg', fixturePath('sample.jpg'));

      await tester.tap(find.text('Choose a file'));
      await pumpUntil(tester, () => visible(tester, 'Batch convert'), reason: 'BatchScreen to open');
      await tester.pumpAndSettle();

      expect(find.byType(BatchScreen), findsOneWidget);
      expect(find.text('2 selected'), findsOneWidget);
      expect(find.text('Convert all to'), findsOneWidget);
      expect(find.text('Convert 2 files'), findsOneWidget);
      // Shared targets for PNG and JPG.
      expect(find.widgetWithText(ChoiceChip, 'JPG'), findsOneWidget);
      expect(find.widgetWithText(ChoiceChip, 'PNG'), findsOneWidget);

      await tester.tap(find.text('Convert 2 files'));
      await pumpUntil(
        tester,
        () => h.controller.history.length == 2 && h.controller.activeJobId == null,
        reason: 'batch conversions to finish',
      );
      await tester.pumpAndSettle();

      expect(h.controller.queue, hasLength(2));
      expect(h.controller.queue.every((j) => j.status == JobStatus.done && j.engine == 'rust'), isTrue);
      expect(find.text('Done'), findsNWidgets(2));
      expect(find.byType(QueueScreen), findsOneWidget);

      await tapTab(tester, 'History');
      expect(find.text('2 records'), findsOneWidget);
      expect(h.controller.history.map((r) => r.outputName), containsAll(['sample.jpg', 'sample.jpg']));
      expect(tester.takeException(), isNull);
    });

    testWidgets('online flow requires explicit consent, can be cancelled, and uploads after confirmation', (tester) async {
      final server = (await tester.runAsync<HostServer>(
        () => HostServer.start(token: 'widget-token', maxUploadMb: 2),
      ))!;
      try {
        final h = await createHarness(tester, size: phoneSize);
        await pumpApp(tester, harness: h);
        await tester.runAsync(() => h.controller.updateSettings(AppSettings(
              onlineEnabled: true,
              onlineEndpoint: server.baseUrl,
              onlineToken: 'widget-token',
            )));
        await tester.pumpAndSettle();
        expect(h.controller.settings.onlineEnabled, isTrue);
        h.platform.queuePickFile('sample.png', samplePngPath());

        await tester.tap(find.text('Choose a file'));
        await pumpUntil(tester, () => visible(tester, 'Convert file'), reason: 'ConvertScreen to open');
        await tester.pumpAndSettle();

        // Enable online mode for this job (Rust-engine JPG target).
        await scrollTo(tester, ConvertScreen, find.text('Process online'));
        expect(find.text('Upload to 127.0.0.1:${server.port} over HTTPS'), findsOneWidget);
        expect(onlineSwitch(), findsOneWidget);
        await tester.tap(onlineSwitch());
        await tester.pumpAndSettle();
        expect(find.text('Upload & convert'), findsOneWidget);

        // First attempt: the user cancels the consent dialog -> nothing leaves the phone.
        await tester.tap(find.widgetWithText(FilledButton, 'Upload & convert'));
        await tester.pumpAndSettle();
        expect(find.text('Upload to convert online?'), findsOneWidget);
        final dialog = find.byType(AlertDialog);
        expect(find.descendant(of: dialog, matching: find.textContaining('"sample.png" will leave this phone')), findsOneWidget);
        expect(find.descendant(of: dialog, matching: find.textContaining('127.0.0.1:${server.port}')), findsWidgets);
        expect(find.descendant(of: dialog, matching: find.textContaining('deleted before the server sends the result back')), findsOneWidget);
        await tester.tap(find.descendant(of: dialog, matching: find.text('Cancel')));
        await tester.pumpAndSettle();
        expect(h.controller.queue, isEmpty);
        expect(find.byType(ConvertScreen), findsOneWidget, reason: 'cancelling consent keeps the user on the convert screen');

        // Second attempt: confirm -> job is queued and uploaded to the real local server.
        await tester.tap(find.widgetWithText(FilledButton, 'Upload & convert'));
        await tester.pumpAndSettle();
        await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Upload & convert')));
        await pumpUntil(
          tester,
          () {
            final job = h.controller.queue.isEmpty ? null : h.controller.queue.first;
            return job != null && JobStatus.isFinished(job.status) && h.controller.activeJobId == null;
          },
          reason: 'online conversion to finish',
        );
        await tester.pumpAndSettle();

        final job = h.controller.queue.single;
        expect(job.online, isTrue);
        expect(job.status, JobStatus.done, reason: '${job.errorCode}: ${job.errorMessage}');
        expect(job.engine, 'online-rust');
        expect(File(job.outputPath!).existsSync(), isTrue);
        expect(File(job.outputPath!).readAsBytesSync().sublist(0, 3), [0xFF, 0xD8, 0xFF]);
        expect(server.workspaceRoot.existsSync() && server.workspaceRoot.listSync().isEmpty, isTrue);

        expect(find.byType(QueueScreen), findsOneWidget);
        expect(find.text('· Online'), findsOneWidget);

        await tapTab(tester, 'History');
        expect(find.text('Online'), findsOneWidget);
        expect(find.text('Online'), findsWidgets);
        expect(find.text('1 record'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.runAsync(() => server.stop());
      }
    });

    testWidgets('online switch is unavailable for platform-engine targets even when online is enabled', (tester) async {
      final h = await createHarness(tester, size: phoneSize);
      await pumpApp(tester, harness: h);
      await tester.runAsync(() => h.controller.updateSettings(const AppSettings(
            onlineEnabled: true,
            onlineEndpoint: 'https://convert.example.com',
          )));
      await tester.pumpAndSettle();
      // Lossy WebP uses FFmpegKit on Android, so it cannot be selected for online processing.
      h.platform.queuePickFile('sample.png', samplePngPath());
      await tester.tap(find.text('Choose a file'));
      await pumpUntil(tester, () => visible(tester, 'Convert file'), reason: 'ConvertScreen to open');
      await tester.pumpAndSettle();

      await scrollTo(tester, ConvertScreen, find.text('Process online'));
      // Default target is JPG (Rust) -> online is possible.
      expect(find.textContaining('Upload to convert.example.com'), findsOneWidget);
      expect(tester.widget<Switch>(onlineSwitch()).onChanged, isNotNull);

      // Switch target to WebP (lossy = media engine) -> online becomes unavailable and disabled.
      await scrollTo(tester, ConvertScreen, find.widgetWithText(ChoiceChip, 'WebP'), delta: -260);
      await tester.tap(find.widgetWithText(ChoiceChip, 'WebP'));
      await tester.pumpAndSettle();
      await scrollTo(tester, ConvertScreen, find.text('Process online'));
      expect(find.text('Not available for this target or settings'), findsOneWidget);
      final disabledSwitch = tester.widget<Switch>(onlineSwitch());
      expect(disabledSwitch.onChanged, isNull);
      expect(disabledSwitch.value, isFalse);

      // Enabling Lossless moves WebP to the Rust engine, so online becomes available again.
      await scrollTo(tester, ConvertScreen, find.text('Lossless'), delta: -260);
      await tester.tap(find.text('Lossless'));
      await tester.pumpAndSettle();
      await scrollTo(tester, ConvertScreen, find.text('Process online'));
      expect(find.textContaining('Upload to convert.example.com'), findsOneWidget);
      expect(tester.widget<Switch>(onlineSwitch()).onChanged, isNotNull);
      expect(tester.takeException(), isNull);
    });
  });
}
