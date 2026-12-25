import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../app_info.dart';
import '../models.dart';
import 'rust_core.dart';

/// Fetches the raw GitHub Releases feed for [uri]. Tests inject a deterministic fake.
typedef ReleaseFeedFetcher = Future<String> Function(Uri uri);

class UpdateCheckException implements Exception {
  const UpdateCheckException(this.message);
  final String message;
  @override
  String toString() => message;
}

enum UpdateCheckStatus { idle, checking, upToDate, available, error }

/// Fetches release metadata and asks the Rust core to compare versions and vet download links.
///
/// Henka never downloads or installs an update by itself: a successful check only exposes an
/// HTTPS GitHub link that the person may choose to open in their browser.
class UpdateService extends ChangeNotifier {
  UpdateService({
    this.core,
    this.appVersion = kAppVersion,
    ReleaseFeedFetcher? fetchFeed,
    Uri? feedUri,
  })  : _fetchFeed = fetchFeed ?? _fetchGitHubFeed,
        _feedUri = feedUri ?? Uri.parse(kUpdateFeedUrl);

  static const int maxFeedBytes = 512 * 1024;
  static const Duration connectTimeout = Duration(seconds: 10);
  static const Duration readTimeout = Duration(seconds: 15);

  final RustCore? core;
  final String appVersion;
  final ReleaseFeedFetcher _fetchFeed;
  final Uri _feedUri;

  UpdateCheckStatus status = UpdateCheckStatus.idle;
  UpdateInfo? info;
  String? errorMessage;
  DateTime? checkedAt;

  bool get checking => status == UpdateCheckStatus.checking;

  /// Runs one update check. Network failures, rate limits, bad responses and missing releases
  /// are turned into friendly messages instead of throwing at the UI.
  Future<void> check() async {
    if (status == UpdateCheckStatus.checking) return;
    status = UpdateCheckStatus.checking;
    errorMessage = null;
    notifyListeners();
    try {
      final raw = await _fetchFeed(_feedUri);
      if (raw.length > maxFeedBytes) {
        throw const UpdateCheckException('GitHub returned an unexpectedly large response.');
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        throw const UpdateCheckException('GitHub returned an unexpected response.');
      }
      final releases = <Map<String, dynamic>>[];
      for (final item in decoded) {
        if (item is Map) releases.add(Map<String, dynamic>.from(item));
        if (releases.length > 50) break;
      }
      final data = (core ?? RustCore()).evaluateReleasesSync(
        currentVersion: appVersion,
        releases: releases,
      );
      final decision = UpdateInfo.fromJson(data);
      info = decision;
      checkedAt = DateTime.now();
      status = decision.updateAvailable ? UpdateCheckStatus.available : UpdateCheckStatus.upToDate;
    } on UpdateCheckException catch (e) {
      errorMessage = e.message;
      status = UpdateCheckStatus.error;
    } on CoreException catch (e) {
      errorMessage = 'Could not read the release information: ${e.message}';
      status = UpdateCheckStatus.error;
    } on FormatException {
      errorMessage = 'GitHub returned an unexpected response.';
      status = UpdateCheckStatus.error;
    } on TimeoutException {
      errorMessage = 'The update check timed out. Check your connection and try again.';
      status = UpdateCheckStatus.error;
    } on HandshakeException {
      errorMessage = 'Could not establish a secure connection to GitHub.';
      status = UpdateCheckStatus.error;
    } on SocketException {
      errorMessage = 'Could not reach GitHub. Check your connection and try again.';
      status = UpdateCheckStatus.error;
    } on HttpException {
      errorMessage = 'Could not reach GitHub. Check your connection and try again.';
      status = UpdateCheckStatus.error;
    } catch (e) {
      errorMessage = 'Could not check for updates right now. Try again later.';
      status = UpdateCheckStatus.error;
    }
    notifyListeners();
  }

  void reset() {
    if (status == UpdateCheckStatus.checking) return;
    status = UpdateCheckStatus.idle;
    info = null;
    errorMessage = null;
    checkedAt = null;
    notifyListeners();
  }

  static Future<String> _fetchGitHubFeed(Uri uri) async {
    final client = HttpClient()..connectionTimeout = connectTimeout;
    try {
      final request = await client.getUrl(uri).timeout(connectTimeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/vnd.github+json');
      request.headers.set(HttpHeaders.userAgentHeader, 'Henka/$kAppVersion (Android; Flutter)');
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final response = await request.close().timeout(readTimeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().catchError((_) {});
        if (response.statusCode == 403 || response.statusCode == 429) {
          throw const UpdateCheckException('GitHub is limiting update checks right now. Try again later.');
        }
        throw UpdateCheckException('GitHub returned HTTP ${response.statusCode}. Try again later.');
      }
      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(readTimeout)) {
        builder.add(chunk);
        if (builder.length > maxFeedBytes) {
          throw const UpdateCheckException('GitHub returned an unexpectedly large response.');
        }
      }
      return utf8.decode(builder.takeBytes());
    } on UpdateCheckException {
      rethrow;
    } on TimeoutException {
      throw const UpdateCheckException('The update check timed out. Check your connection and try again.');
    } on HandshakeException {
      throw const UpdateCheckException('Could not establish a secure connection to GitHub.');
    } on SocketException {
      throw const UpdateCheckException('Could not reach GitHub. Check your connection and try again.');
    } on HttpException {
      throw const UpdateCheckException('Could not reach GitHub. Check your connection and try again.');
    } on FormatException {
      throw const UpdateCheckException('GitHub returned an unexpected response.');
    } finally {
      client.close(force: true);
    }
  }
}
