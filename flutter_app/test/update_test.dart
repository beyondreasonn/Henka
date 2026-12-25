// Tests for the in-app update checker: Rust evaluation through the real host library,
// the Dart fetch/state wrapper, and the Settings UI states.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:henka/app_info.dart';
import 'package:henka/core/rust_core.dart';
import 'package:henka/core/update_service.dart';
import 'package:henka/ui/settings_screen.dart';
import 'package:material_ui/material_ui.dart';

import 'test_support.dart';
import 'widget_test.dart' show phoneSize, pumpApp, pumpUntil, scrollTo, tapTab, visible;

const String apkUrl =
    'https://github.com/beyondreasonn/Henka/releases/download/v0.3.0/Henka-0.3.0-arm64-release.apk';
const String checksumUrl = '$apkUrl.sha256';
const String releaseUrl = 'https://github.com/beyondreasonn/Henka/releases/tag/v0.3.0';

Map<String, dynamic> releaseEntry(
  String tag, {
  bool draft = false,
  bool prerelease = false,
  String body = '',
  List<Map<String, dynamic>> assets = const [],
}) =>
    {
      'tag_name': tag,
      'name': 'Henka $tag',
      'draft': draft,
      'prerelease': prerelease,
      'html_url': 'https://github.com/beyondreasonn/Henka/releases/tag/$tag',
      'body': body,
      'published_at': '2026-12-25T00:00:00Z',
      'assets': assets,
    };

Map<String, dynamic> apkAsset({String name = 'Henka-0.3.0-arm64-release.apk', String? url}) => {
      'name': name,
      'browser_download_url': url ?? apkUrl,
      'size': 1234567,
    };

void main() {
  late RustCore core;

  setUpAll(() {
    core = hostRustCore();
  });

  group('UpdateService', () {
    test('never contacts the network until check() is called', () {
      var calls = 0;
      final service = UpdateService(
        core: core,
        fetchFeed: (uri) async {
          calls++;
          return '[]';
        },
      );
      addTearDown(service.dispose);
      expect(service.status, UpdateCheckStatus.idle);
      expect(calls, 0);
    });

    test('reports up-to-date and update-available states from the feed', () async {
      final requested = <Uri>[];
      final responses = <String>[
        jsonEncode([releaseEntry('v0.2.0'), releaseEntry('v0.1.0')]),
        jsonEncode([
          releaseEntry(
            'v0.3.0',
            body: '## Highlights\n- Image to PDF\n- Update checker',
            assets: [
              apkAsset(),
              apkAsset(name: 'Henka-0.3.0-arm64-release.apk.sha256', url: checksumUrl),
            ],
          ),
          releaseEntry('v0.4.0', prerelease: true, assets: [apkAsset()]),
          releaseEntry('v0.5.0', draft: true, assets: [apkAsset()]),
        ]),
      ];
      final service = UpdateService(
        core: core,
        fetchFeed: (uri) async {
          requested.add(uri);
          return responses.removeAt(0);
        },
      );
      addTearDown(service.dispose);

      await service.check();
      expect(requested.single.toString(), kUpdateFeedUrl);
      expect(service.status, UpdateCheckStatus.upToDate);
      expect(service.errorMessage, isNull);
      expect(service.info!.updateAvailable, isFalse);
      expect(service.info!.latestVersion, '0.2.0');
      expect(service.info!.downloadUrl, isNull);
      expect(service.checkedAt, isNotNull);

      await service.check();
      expect(service.status, UpdateCheckStatus.available);
      final info = service.info!;
      expect(info.currentVersion, kAppVersion);
      expect(info.latestVersion, '0.3.0');
      expect(info.updateAvailable, isTrue);
      expect(info.releaseNotes, contains('Image to PDF'));
      expect(info.releaseUrl, releaseUrl);
      expect(info.downloadUrl, apkUrl);
      expect(info.downloadName, 'Henka-0.3.0-arm64-release.apk');
      expect(info.checksumUrl, checksumUrl);
      expect(info.apkSize, 1234567);
    });

    test('drops download links that are not official GitHub HTTPS asset URLs', () async {
      final service = UpdateService(
        core: core,
        fetchFeed: (uri) async => jsonEncode([
          releaseEntry('v0.3.0', assets: [
            apkAsset(name: 'Henka-0.3.0.apk', url: 'http://github.com/beyondreasonn/Henka/releases/download/v0.3.0/a.apk'),
          ]),
        ]),
      );
      addTearDown(service.dispose);
      await service.check();
      expect(service.status, UpdateCheckStatus.available);
      expect(service.info!.downloadUrl, isNull);
      expect(service.info!.releaseUrl, releaseUrl, reason: 'release page is rebuilt from the vetted tag');
    });

    test('ignores malformed entries without crashing', () async {
      final service = UpdateService(
        core: core,
        fetchFeed: (uri) async => jsonEncode([
          null,
          42,
          'not a release',
          {'tag_name': 7},
          {'tag_name': 'not-semver'},
        ]),
      );
      addTearDown(service.dispose);
      await service.check();
      expect(service.status, UpdateCheckStatus.upToDate);
      expect(service.info!.latestVersion, isNull);
    });

    test('turns network, size, JSON and shape failures into friendly errors', () async {
      Future<UpdateService> failing(ReleaseFeedFetcher fetch) async {
        final service = UpdateService(core: core, fetchFeed: fetch);
        addTearDown(service.dispose);
        await service.check();
        return service;
      }

      var service = await failing((uri) async => throw const SocketException('offline'));
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('Could not reach GitHub'));
      expect(service.info, isNull);

      service = await failing((uri) async => throw TimeoutException('slow'));
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('timed out'));

      service = await failing((uri) async => throw const HandshakeException('bad cert'));
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('secure connection'));

      service = await failing((uri) async => 'not json');
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('unexpected response'));

      service = await failing((uri) async => '{"message":"rate limited"}');
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('unexpected response'));

      service = await failing((uri) async => 'x' * (UpdateService.maxFeedBytes + 1));
      expect(service.status, UpdateCheckStatus.error);
      expect(service.errorMessage, contains('unexpectedly large'));

      // A cleared error can be retried successfully.
      final ok = UpdateService(core: core, fetchFeed: (uri) async => '[]');
      addTearDown(ok.dispose);
      await ok.check();
      expect(ok.status, UpdateCheckStatus.upToDate);
      expect(ok.errorMessage, isNull);
    });

    test('ignores a second check while one is already in flight', () async {
      final gate = Completer<String>();
      var calls = 0;
      final service = UpdateService(
        core: core,
        fetchFeed: (uri) {
          calls++;
          return gate.future;
        },
      );
      addTearDown(service.dispose);
      final first = service.check();
      expect(service.status, UpdateCheckStatus.checking);
      final second = service.check();
      gate.complete('[]');
      await Future.wait([first, second]);
      expect(calls, 1);
      expect(service.status, UpdateCheckStatus.upToDate);
    });
  });

  group('Settings update card', () {
    testWidgets('shows idle, up-to-date, available, link and error states without auto-checking', (tester) async {
      final core = hostRustCore();
      var calls = 0;
      var mode = 'uptodate';
      final updateService = UpdateService(
        core: core,
        fetchFeed: (uri) async {
          calls++;
          switch (mode) {
            case 'available':
              return jsonEncode([
                releaseEntry(
                  'v0.3.0',
                  body: 'Image to PDF\nFaster Rust engine',
                  assets: [
                    apkAsset(),
                    apkAsset(name: 'Henka-0.3.0-arm64-release.apk.sha256', url: checksumUrl),
                  ],
                ),
              ]);
            case 'error':
              throw const SocketException('offline');
            default:
              return jsonEncode([releaseEntry('v0.2.0')]);
          }
        },
      );
      addTearDown(updateService.dispose);
      tester.view.physicalSize = phoneSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = (await tester.runAsync<ControllerHarness>(
        () => makeController(init: false, coreOverride: core, updateService: updateService),
      ))!;
      addTearDown(h.dispose);
      await pumpApp(tester, harness: h);
      await tapTab(tester, 'Settings');
      await scrollTo(tester, SettingsScreen, find.text('Updates'));
      expect(calls, 0, reason: 'opening Settings must not trigger an update check');
      expect(find.text('Checks GitHub Releases · never installs automatically'), findsOneWidget);
      expect(find.widgetWithText(OutlinedButton, 'Check for updates'), findsOneWidget);

      // Up-to-date state.
      await tester.tap(find.widgetWithText(OutlinedButton, 'Check for updates'));
      await pumpUntil(tester, () => visible(tester, "You're up to date"), reason: 'up-to-date state');
      expect(calls, 1);
      expect(find.text('Installed 0.2.0 · latest release 0.2.0'), findsOneWidget);

      // Update-available state.
      mode = 'available';
      await scrollTo(tester, SettingsScreen, find.text('Check again'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Check again'));
      await pumpUntil(tester, () => visible(tester, 'Update available'), reason: 'available state');
      expect(calls, 2);
      expect(find.text('Installed 0.2.0 · Available 0.3.0'), findsOneWidget);
      await scrollTo(tester, SettingsScreen, find.text("What's new"));
      expect(find.textContaining('Faster Rust engine'), findsOneWidget);

      // Download + release links open in the external browser only when tapped.
      await scrollTo(tester, SettingsScreen, find.text('Download APK'));
      expect(h.platform.openedUrls, isEmpty, reason: 'nothing is opened automatically');
      await tester.tap(find.text('Download APK'));
      await pumpUntil(tester, () => h.platform.openedUrls.length == 1, reason: 'download link');
      expect(h.platform.openedUrls.last, apkUrl);

      await scrollTo(tester, SettingsScreen, find.text('Release page'));
      await tester.tap(find.text('Release page'));
      await pumpUntil(tester, () => h.platform.openedUrls.length == 2, reason: 'release page link');
      expect(h.platform.openedUrls.last, releaseUrl);
      expect(find.textContaining('never downloads or installs updates automatically'), findsOneWidget);

      // Error state with a retry action.
      mode = 'error';
      await scrollTo(tester, SettingsScreen, find.text('Check again'));
      await tester.tap(find.widgetWithText(TextButton, 'Check again'));
      await pumpUntil(tester, () => updateService.status == UpdateCheckStatus.error, reason: 'error state');
      // The shorter error card may sit just above the lazy list viewport; scroll back to it.
      await scrollTo(tester, SettingsScreen, find.text('Try again'), delta: -240);
      expect(find.textContaining('Could not reach GitHub'), findsOneWidget);
      await tester.tap(find.widgetWithText(OutlinedButton, 'Try again'));
      await pumpUntil(tester, () => calls == 4, reason: 'retry request');
      expect(tester.takeException(), isNull);
    });

    testWidgets('a failing browser hand-off is reported without crashing', (tester) async {
      final core = hostRustCore();
      final updateService = UpdateService(
        core: core,
        fetchFeed: (uri) async => jsonEncode([
          releaseEntry('v0.3.0', body: 'Notes'),
        ]),
      );
      addTearDown(updateService.dispose);
      tester.view.physicalSize = phoneSize;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final h = (await tester.runAsync<ControllerHarness>(
        () => makeController(init: false, coreOverride: core, updateService: updateService),
      ))!;
      addTearDown(h.dispose);
      h.platform.openUrlOk = false;
      await pumpApp(tester, harness: h);
      await tapTab(tester, 'Settings');
      await scrollTo(tester, SettingsScreen, find.text('Updates'));
      await tester.tap(find.widgetWithText(OutlinedButton, 'Check for updates'));
      await pumpUntil(tester, () => visible(tester, 'Update available'), reason: 'available state');
      expect(find.text('Download APK'), findsNothing, reason: 'no APK asset in this release');
      await scrollTo(tester, SettingsScreen, find.text('Release page'));
      await tester.tap(find.text('Release page'));
      await pumpUntil(
        tester,
        () => find.text('Could not open the release page link.').evaluate().isNotEmpty,
        reason: 'failure snackbar',
      );
      expect(h.platform.openedUrls.single, releaseUrl);
      expect(tester.takeException(), isNull);
    });
  });
}
