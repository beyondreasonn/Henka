import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../models.dart';

const int kMaxOnlineUploadBytes = 256 * 1024 * 1024;
const int kMaxOnlineDownloadBytes = 512 * 1024 * 1024;

bool isLoopbackHost(String host) {
  final lower = host.toLowerCase();
  return lower == '127.0.0.1' || lower == 'localhost' || lower == '::1';
}

/// Returns null when [raw] is an acceptable online endpoint, otherwise a short explanation.
String? onlineEndpointError(String raw, {bool allowInsecureLoopback = false}) {
  final text = raw.trim();
  if (text.isEmpty) return 'Enter a server URL.';
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return 'That is not a valid URL.';
  if (uri.userInfo.isNotEmpty) return 'Do not put credentials in the URL; use the access token field.';
  if (uri.hasQuery || uri.hasFragment) return 'Use a base URL without query parameters or fragments.';
  if (uri.scheme == 'https') return null;
  if (uri.scheme == 'http' && allowInsecureLoopback && isLoopbackHost(uri.host)) return null;
  return 'Online endpoints must use HTTPS.';
}

Uri? parseOnlineEndpoint(String raw, {bool allowInsecureLoopback = false}) {
  if (onlineEndpointError(raw, allowInsecureLoopback: allowInsecureLoopback) != null) return null;
  return Uri.parse(raw.trim());
}

Uri convertUriFor(Uri endpoint) {
  var path = endpoint.path;
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return endpoint.replace(path: '$path/v1/convert', query: null, fragment: null);
}

String endpointHostLabel(Uri endpoint) {
  final host = endpoint.host.contains(':') ? '[${endpoint.host}]' : endpoint.host;
  final defaultPort = endpoint.scheme == 'https' ? 443 : 80;
  return endpoint.hasPort && endpoint.port != defaultPort ? '$host:${endpoint.port}' : host;
}

class OnlineException implements Exception {
  const OnlineException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

/// Cooperative cancellation shared by the queue controller and an in-flight HTTP request.
class CancellationSignal {
  bool _cancelled = false;
  void Function()? _onCancel;

  bool get cancelled => _cancelled;

  void cancel() {
    _cancelled = true;
    _onCancel?.call();
  }

  void bind(void Function() callback) {
    _onCancel = callback;
    if (_cancelled) callback();
  }

  void clear() {
    _onCancel = null;
  }
}

class OnlineResult {
  const OnlineResult({
    required this.bytes,
    required this.outputFormat,
    required this.validation,
    required this.warnings,
    required this.engine,
  });

  final Uint8List bytes;
  final String outputFormat;
  final String validation;
  final List<String> warnings;
  final String engine;
}

/// Minimal raw-body HTTP client for the self-hosted Henka online conversion server.
///
/// The endpoint must be HTTPS (loopback HTTP is permitted only by tests). No file content
/// or access token is ever logged; the token travels in the `X-Henka-Token` header, never
/// in the URL or query string.
class OnlineClient {
  OnlineClient({
    required this.endpoint,
    this.token = '',
    this.allowInsecureLoopback = false,
    this.connectTimeout = const Duration(seconds: 20),
    this.responseTimeout = const Duration(seconds: 120),
  });

  final Uri endpoint;
  final String token;
  final bool allowInsecureLoopback;
  final Duration connectTimeout;
  final Duration responseTimeout;

  Future<OnlineResult> convert({
    required String jobId,
    required String inputPath,
    required String displayName,
    required String outputFormat,
    required ConvertSettings settings,
    required bool animated,
    required int pages,
    required CancellationSignal signal,
    void Function(String stage, int percent)? onStage,
  }) async {
    final endpointProblem = onlineEndpointError(endpoint.toString(), allowInsecureLoopback: allowInsecureLoopback);
    if (endpointProblem != null) {
      throw OnlineException('ONLINE_BAD_ENDPOINT', endpointProblem);
    }
    if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
    // Refuse passwords before touching the network: encrypted archives never go online.
    if (settings.password != null && settings.password!.isNotEmpty) {
      throw const OnlineException(
        'ONLINE_PASSWORD_NOT_SUPPORTED',
        'Encrypted archives must be converted on-device; passwords are never uploaded.',
      );
    }

    final file = File(inputPath);
    int length;
    try {
      length = await file.length();
    } on FileSystemException catch (e) {
      throw OnlineException('ONLINE_FILE_ERROR', 'Could not read the file to upload: ${e.message}');
    }
    if (length <= 0) throw const OnlineException('ONLINE_EMPTY_FILE', 'The file is empty.');
    if (length > kMaxOnlineUploadBytes) {
      throw const OnlineException(
        'ONLINE_TOO_LARGE',
        'This file is larger than the 256 MB online upload limit. Use on-device conversion instead.',
      );
    }

    final client = HttpClient()
      ..connectionTimeout = connectTimeout
      ..idleTimeout = const Duration(seconds: 30)
      ..userAgent = 'Henka/0.2.0 (Android; Flutter)';
    HttpClientRequest? request;
    var totalReceived = 0;

    try {
      onStage?.call('Connecting', 3);
      final uri = convertUriFor(endpoint);
      HttpClientRequest req;
      try {
        req = await client.postUrl(uri).timeout(connectTimeout);
      } on TimeoutException {
        throw const OnlineException('ONLINE_TIMEOUT', 'The online server did not respond. Check the endpoint and your connection.');
      } on SocketException catch (e) {
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException('ONLINE_UNREACHABLE', 'Could not reach the online server: ${e.message}');
      } on HandshakeException catch (e) {
        throw OnlineException('ONLINE_TLS_ERROR', 'Secure connection failed: ${e.message}');
      } on HttpException catch (e) {
        throw OnlineException('ONLINE_UNREACHABLE', 'Could not reach the online server: ${e.message}');
      } on ArgumentError catch (e) {
        throw OnlineException('ONLINE_BAD_ENDPOINT', 'Invalid online endpoint: ${e.message}');
      }
      request = req;

      req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
      req.headers.set('X-Henka-Output', outputFormat);
      req.headers.set('X-Henka-Settings', jsonEncode(settings.toJson(includePassword: false)));
      req.headers.set('X-Henka-Display-Name', Uri.encodeComponent(displayName));
      req.headers.set('X-Henka-Animated', animated ? 'true' : 'false');
      req.headers.set('X-Henka-Pages', '${pages < 1 ? 1 : pages}');
      req.headers.set('X-Henka-Job-Id', jobId);
      if (token.isNotEmpty) req.headers.set('X-Henka-Token', token);
      req.contentLength = length;

      signal.bind(() {
        try {
          req.abort(const OnlineException('CANCELLED', 'Conversion was cancelled.'));
        } catch (_) {}
      });

      // `addStream` (unlike a manual `add` loop) reports socket resets as a catchable error
      // instead of letting dart:io raise an uncaught asynchronous write failure.
      var sent = 0;
      final progressStream = file.openRead().map((chunk) {
        if (signal.cancelled) {
          throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        }
        sent += chunk.length;
        onStage?.call('Uploading', 5 + ((sent / length) * 45).floor().clamp(0, 45));
        return chunk;
      });
      try {
        await req.addStream(progressStream);
        if (signal.cancelled) {
          req.abort();
          throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        }
        await req.flush();
      } on OnlineException {
        try {
          req.abort();
        } catch (_) {}
        rethrow;
      } on FileSystemException catch (e) {
        try {
          req.abort();
        } catch (_) {}
        throw OnlineException('ONLINE_FILE_ERROR', 'Could not read the file to upload: ${e.message}');
      } on SocketException catch (e) {
        try {
          req.abort();
        } catch (_) {}
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException(
          'ONLINE_UPLOAD_FAILED',
          'Upload was interrupted: ${e.message}. The server may have rejected the file (check its size limit and access token).',
        );
      } on HttpException catch (e) {
        try {
          req.abort();
        } catch (_) {}
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException(
          'ONLINE_UPLOAD_FAILED',
          'Upload was interrupted: ${e.message}. The server may have rejected the file (check its size limit and access token).',
        );
      }

      if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
      onStage?.call('Server converting', 60);
      signal.bind(() => client.close(force: true));

      HttpClientResponse response;
      try {
        response = await req.close().timeout(responseTimeout);
      } on TimeoutException {
        throw const OnlineException('ONLINE_TIMEOUT', 'The server took too long to convert the file. Try again or use on-device conversion.');
      } on SocketException catch (e) {
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException('ONLINE_INTERRUPTED', 'The connection was interrupted while waiting for the server: ${e.message}');
      } on HttpException catch (e) {
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException('ONLINE_INTERRUPTED', 'The connection was interrupted while waiting for the server: ${e.message}');
      }

      if (response.statusCode != HttpStatus.ok) {
        final body = await _readLimited(response, 64 * 1024);
        throw _errorForStatus(response.statusCode, body);
      }

      final contentLength = response.contentLength;
      final builder = BytesBuilder(copy: false);
      try {
        await for (final chunk in response.timeout(responseTimeout)) {
          if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
          totalReceived += chunk.length;
          if (totalReceived > kMaxOnlineDownloadBytes) {
            throw const OnlineException('ONLINE_RESPONSE_TOO_LARGE', 'The server response exceeded the 512 MB download limit.');
          }
          builder.add(chunk);
          if (contentLength > 0) {
            onStage?.call('Downloading result', 70 + ((totalReceived / contentLength) * 20).floor().clamp(0, 20));
          }
        }
      } on OnlineException {
        rethrow;
      } on TimeoutException {
        throw const OnlineException('ONLINE_TIMEOUT', 'The server stopped sending the converted file.');
      } on SocketException catch (e) {
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException('ONLINE_INTERRUPTED', 'The download was interrupted: ${e.message}');
      } on HttpException catch (e) {
        if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
        throw OnlineException('ONLINE_INTERRUPTED', 'The download was interrupted: ${e.message}');
      }

      if (signal.cancelled) throw const OnlineException('CANCELLED', 'Conversion was cancelled.');
      final bytes = builder.takeBytes();
      if (bytes.isEmpty) {
        throw const OnlineException('ONLINE_EMPTY_RESPONSE', 'The server returned an empty file.');
      }
      List<String> warnings = const [];
      final rawWarnings = response.headers.value('x-henka-warnings');
      if (rawWarnings != null && rawWarnings.isNotEmpty) {
        try {
          final decoded = jsonDecode(Uri.decodeComponent(rawWarnings));
          if (decoded is List) warnings = decoded.map((e) => e.toString()).toList();
        } catch (_) {
          warnings = const [];
        }
      }
      return OnlineResult(
        bytes: bytes,
        outputFormat: response.headers.value('x-henka-output-format') ?? outputFormat,
        validation: response.headers.value('x-henka-validation') ?? '',
        warnings: warnings,
        engine: response.headers.value('x-henka-engine') ?? 'online-rust',
      );
    } on OnlineException {
      rethrow;
    } on FileSystemException catch (e) {
      throw OnlineException('ONLINE_FILE_ERROR', 'Local file error: ${e.message}');
    } finally {
      signal.clear();
      try {
        request?.abort();
      } catch (_) {}
      client.close(force: true);
    }
  }

  Future<List<int>> _readLimited(Stream<List<int>> stream, int limit) async {
    final builder = BytesBuilder(copy: false);
    var total = 0;
    try {
      await for (final chunk in stream.timeout(const Duration(seconds: 15))) {
        total += chunk.length;
        if (total > limit) break;
        builder.add(chunk);
      }
    } catch (_) {
      // A truncated error body is fine; fall back to the HTTP status code.
    }
    return builder.takeBytes();
  }

  OnlineException _errorForStatus(int status, List<int> bodyBytes) {
    String? code;
    String? message;
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is Map) {
        final error = decoded['error'];
        if (error is Map) {
          code = error['code']?.toString();
          message = error['message']?.toString();
        }
      }
    } catch (_) {}
    final fallback = switch (status) {
      401 => const OnlineException('ONLINE_UNAUTHORIZED', 'The server rejected the request (401). Check the access token.'),
      404 => const OnlineException('ONLINE_NOT_FOUND', 'The server did not find /v1/convert (404). Check the endpoint URL.'),
      413 => const OnlineException('ONLINE_TOO_LARGE', 'The file is larger than this server accepts (413). Try on-device conversion.'),
      415 || 422 => const OnlineException('ONLINE_UNSUPPORTED', 'This conversion is not supported by the online server. Use on-device conversion.'),
      >= 500 => OnlineException('ONLINE_SERVER_ERROR', 'The online server failed ($status). Try again later or use on-device conversion.'),
      _ => OnlineException('ONLINE_HTTP_ERROR', 'The online server returned HTTP $status.'),
    };
    if (code == null || code.isEmpty) return fallback;
    return OnlineException(code, (message == null || message.isEmpty) ? fallback.message : message);
  }
}
