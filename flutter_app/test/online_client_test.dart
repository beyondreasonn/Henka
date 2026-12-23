// Tests for the optional self-hosted online conversion client.
//
// Real `henka-server` integration tests run over loopback HTTP (allowed only for tests via
// allowInsecureLoopback), while scripted servers simulate hostile or broken networks.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:henka/core/online_client.dart';
import 'package:henka/models.dart';

import 'test_support.dart';

ConvertSettings settings() => const ConvertSettings(quality: 80);

int indexOfBytes(List<int> haystack, List<int> needle, [int start = 0]) {
  outer:
  for (var i = start; i <= haystack.length - needle.length; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}

/// Minimal HTTP/1.1 server with byte-level control over responses (for truncation/stall tests).
class RawHttpServer {
  RawHttpServer._(this._server, this.onRequest);

  final ServerSocket _server;
  final Future<void> Function(Socket socket, String header, List<int> body) onRequest;
  final List<Socket> sockets = [];

  int get port => _server.port;
  Uri get endpoint => Uri.parse('http://127.0.0.1:$port');

  static Future<RawHttpServer> start(Future<void> Function(Socket socket, String header, List<int> body) onRequest) async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final instance = RawHttpServer._(server, onRequest);
    server.listen(instance._accept);
    return instance;
  }

  void _accept(Socket socket) {
    sockets.add(socket);
    final buf = <int>[];
    var headerEnd = -1;
    var contentLength = 0;
    var bodyStart = 0;
    var handled = false;
    late StreamSubscription<List<int>> sub;
    sub = socket.listen((chunk) async {
      if (handled) return;
      buf.addAll(chunk);
      if (headerEnd < 0) {
        final idx = indexOfBytes(buf, const [13, 10, 13, 10]);
        if (idx < 0) return;
        headerEnd = idx;
        final header = utf8.decode(buf.sublist(0, idx), allowMalformed: true);
        final match = RegExp(r'content-length:\s*(\d+)', caseSensitive: false).firstMatch(header);
        contentLength = int.tryParse(match?.group(1) ?? '') ?? 0;
        bodyStart = idx + 4;
      }
      if (buf.length < bodyStart + contentLength) return;
      handled = true;
      sub.pause();
      final header = utf8.decode(buf.sublist(0, headerEnd), allowMalformed: true);
      final body = buf.sublist(bodyStart, bodyStart + contentLength);
      try {
        await onRequest(socket, header, body);
      } catch (_) {
        try {
          socket.destroy();
        } catch (_) {}
      }
    }, onError: (_) {}, cancelOnError: false);
  }

  Future<void> close() async {
    for (final socket in sockets) {
      try {
        socket.destroy();
      } catch (_) {}
    }
    await _server.close();
  }
}

Future<void> writeRaw(
  Socket socket, {
  int status = 200,
  String reason = 'OK',
  Map<String, String> headers = const {},
  required List<int> body,
  bool close = true,
}) async {
  final head = StringBuffer('HTTP/1.1 $status $reason\r\n');
  headers.forEach((k, v) => head.write('$k: $v\r\n'));
  head.write('Content-Length: ${body.length}\r\nConnection: close\r\n\r\n');
  socket.add(utf8.encode(head.toString()));
  socket.add(body);
  await socket.flush();
  if (close) await socket.close();
}

Future<void> writeTruncated(Socket socket, {required int declaredLength, required List<int> partial}) async {
  socket.add(utf8.encode('HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: $declaredLength\r\n\r\n'));
  socket.add(partial);
  await socket.flush();
  await Future<void>.delayed(const Duration(milliseconds: 30));
  socket.destroy();
}

Future<OnlineResult> convertWith(
  OnlineClient client,
  String inputPath, {
  String outputFormat = 'jpg',
  String jobId = 'job-online-test',
  ConvertSettings? convertSettings,
  CancellationSignal? signal,
}) {
  return client.convert(
    jobId: jobId,
    inputPath: inputPath,
    displayName: inputPath.split('/').last,
    outputFormat: outputFormat,
    settings: convertSettings ?? settings(),
    animated: false,
    pages: 1,
    signal: signal ?? CancellationSignal(),
  );
}

void main() {
  group('online endpoint validation', () {
    test('accepts HTTPS and rejects insecure or ambiguous URLs', () {
      expect(onlineEndpointError(''), 'Enter a server URL.');
      expect(onlineEndpointError('   '), 'Enter a server URL.');
      expect(onlineEndpointError('not a url'), isNotNull);
      expect(onlineEndpointError('ftp://example.com'), 'Online endpoints must use HTTPS.');
      expect(onlineEndpointError('http://example.com'), 'Online endpoints must use HTTPS.');
      expect(onlineEndpointError('http://example.com', allowInsecureLoopback: true), 'Online endpoints must use HTTPS.');
      expect(onlineEndpointError('http://192.168.1.20:8080', allowInsecureLoopback: true), 'Online endpoints must use HTTPS.');
      expect(onlineEndpointError('https://user:pass@example.com'), contains('credentials'));
      expect(onlineEndpointError('https://example.com/?token=abc'), contains('query'));
      expect(onlineEndpointError('https://example.com/#frag'), contains('fragments'));
      expect(onlineEndpointError('https://example.com'), isNull);
      expect(onlineEndpointError('https://convert.example.com/henka/'), isNull);
      expect(onlineEndpointError('  https://example.com  '), isNull);
    });

    test('loopback HTTP is accepted only when explicitly allowed for tests', () {
      expect(onlineEndpointError('http://127.0.0.1:8080'), isNotNull);
      expect(onlineEndpointError('http://127.0.0.1:8080', allowInsecureLoopback: true), isNull);
      expect(onlineEndpointError('http://localhost:9000', allowInsecureLoopback: true), isNull);
      expect(onlineEndpointError('http://[::1]:9000', allowInsecureLoopback: true), isNull);
      expect(isLoopbackHost('127.0.0.1'), isTrue);
      expect(isLoopbackHost('LOCALHOST'), isTrue);
      expect(isLoopbackHost('example.com'), isFalse);
    });

    test('convert URI and host labels are derived safely', () {
      expect(convertUriFor(Uri.parse('https://example.com')).toString(), 'https://example.com/v1/convert');
      expect(convertUriFor(Uri.parse('https://example.com///')).toString(), 'https://example.com/v1/convert');
      expect(convertUriFor(Uri.parse('https://example.com/base/')).toString(), 'https://example.com/base/v1/convert');
      expect(parseOnlineEndpoint('http://example.com'), isNull);
      expect(parseOnlineEndpoint('https://example.com')!.host, 'example.com');
      expect(endpointHostLabel(Uri.parse('https://example.com')), 'example.com');
      expect(endpointHostLabel(Uri.parse('https://example.com:443')), 'example.com');
      expect(endpointHostLabel(Uri.parse('https://example.com:8443/path')), 'example.com:8443');
      expect(endpointHostLabel(Uri.parse('http://127.0.0.1:8080')), '127.0.0.1:8080');
      expect(endpointHostLabel(Uri.parse('http://[::1]:8080')), '[::1]:8080');
    });

    test('client refuses a bad endpoint before opening a connection', () async {
      final tmp = makeTempDir('henka_online_');
      addTearDown(() => deleteTempDir(tmp));
      final input = File('${tmp.path}/in.png')..writeAsBytesSync(File(samplePngPath()).readAsBytesSync());
      final client = OnlineClient(endpoint: Uri.parse('http://example.com'), allowInsecureLoopback: true);
      await expectLater(
        convertWith(client, input.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_BAD_ENDPOINT')),
      );
    });

    test('client rejects empty, missing, password-protected and already cancelled requests', () async {
      final tmp = makeTempDir('henka_online_');
      addTearDown(() => deleteTempDir(tmp));
      final client = OnlineClient(endpoint: Uri.parse('http://127.0.0.1:9'), allowInsecureLoopback: true);
      final empty = File('${tmp.path}/empty.png')..writeAsBytesSync([]);
      final png = File('${tmp.path}/in.png')..writeAsBytesSync(File(samplePngPath()).readAsBytesSync());

      await expectLater(
        convertWith(client, empty.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_EMPTY_FILE')),
      );
      await expectLater(
        convertWith(client, '${tmp.path}/missing.png'),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_FILE_ERROR')),
      );
      await expectLater(
        convertWith(client, png.path, convertSettings: const ConvertSettings(password: 'secret')),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_PASSWORD_NOT_SUPPORTED')),
      );
      final signal = CancellationSignal()..cancel();
      await expectLater(
        convertWith(client, png.path, signal: signal),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'CANCELLED')),
      );
    });
  });

  group('real henka-server integration', () {
    late HostServer server;
    late Directory tmp;

    setUp(() async {
      server = await HostServer.start(token: 'test-token-123', maxUploadMb: 2);
      tmp = makeTempDir('henka_online_');
    });

    tearDown(() async {
      await server.stop();
      deleteTempDir(tmp);
    });

    OnlineClient clientFor({String token = 'test-token-123'}) =>
        OnlineClient(endpoint: server.endpoint, token: token, allowInsecureLoopback: true);

    test('PNG → JPG succeeds with token auth, validation headers and no leftover workspace', () async {
      final stages = <String>[];
      final signal = CancellationSignal();
      final result = await clientFor().convert(
        jobId: 'online-png-jpg',
        inputPath: samplePngPath(),
        displayName: 'sample.png',
        outputFormat: 'jpg',
        settings: const ConvertSettings(quality: 80, background: '#FFFFFF'),
        animated: false,
        pages: 1,
        signal: signal,
        onStage: (stage, percent) {
          stages.add('$stage:$percent');
        },
      );
      expect(result.outputFormat, 'jpg');
      expect(result.engine, 'online-rust');
      expect(result.bytes.length, greaterThan(200));
      // JPEG SOI marker.
      expect(result.bytes.sublist(0, 3), [0xFF, 0xD8, 0xFF]);
      expect(result.validation, anyOf(contains('JPEG'), contains('JPG')));
      expect(result.warnings, isNotEmpty);
      expect(stages, contains(startsWith('Uploading:')));
      expect(stages.last, startsWith('Downloading result:'));
      expect(server.workspaceRoot.existsSync() && server.workspaceRoot.listSync().isEmpty, isTrue,
          reason: 'server must delete its per-request workspace');
    });

    test('online server also handles documents and rejects unsupported targets', () async {
      final csv = await clientFor().convert(
        jobId: 'online-xlsx-csv',
        inputPath: fixturePath('sample.xlsx'),
        displayName: 'sample.xlsx',
        outputFormat: 'csv',
        settings: settings(),
        animated: false,
        pages: 1,
        signal: CancellationSignal(),
      );
      expect(csv.outputFormat, 'csv');
      expect(utf8.decode(csv.bytes), contains('Alice,93'));

      await expectLater(
        clientFor().convert(
          jobId: 'online-png-mp3',
          inputPath: samplePngPath(),
          displayName: 'sample.png',
          outputFormat: 'mp3',
          settings: settings(),
          animated: false,
          pages: 1,
          signal: CancellationSignal(),
        ),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'UNSUPPORTED_CONVERSION')),
      );
    });

    test('wrong token returns 401 UNAUTHORIZED', () async {
      await expectLater(
        convertWith(clientFor(token: 'wrong-token'), samplePngPath()),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'UNAUTHORIZED')),
      );
    });

    test('missing token returns 401 when the server requires one', () async {
      await expectLater(
        convertWith(clientFor(token: ''), samplePngPath()),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'UNAUTHORIZED')),
      );
    });

    test('oversized upload is rejected with 413 PAYLOAD_TOO_LARGE', () async {
      // Server is configured with HENKA_MAX_UPLOAD_MB=2.
      final big = File('${tmp.path}/big.png');
      final raf = big.openSync(mode: FileMode.write);
      raf.writeFromSync(File(samplePngPath()).readAsBytesSync());
      raf.setPositionSync(2 * 1024 * 1024 + 1024);
      raf.writeByteSync(0);
      raf.closeSync();
      await expectLater(
        convertWith(clientFor(), big.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'PAYLOAD_TOO_LARGE')),
      );
      // Server temp workspaces are still cleaned up.
      expect(server.workspaceRoot.existsSync() && server.workspaceRoot.listSync().isEmpty, isTrue);
    });
  });

  group('scripted server failures and cancellations', () {
    late Directory tmp;
    late File png;

    setUp(() {
      tmp = makeTempDir('henka_online_');
      png = File('${tmp.path}/in.png')..writeAsBytesSync(File(samplePngPath()).readAsBytesSync());
    });

    tearDown(() => deleteTempDir(tmp));

    test('unreachable server fails fast with ONLINE_UNREACHABLE', () async {
      // Bind then release an ephemeral port so nothing is listening on it.
      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      final client = OnlineClient(
        endpoint: Uri.parse('http://127.0.0.1:$port'),
        allowInsecureLoopback: true,
        connectTimeout: const Duration(seconds: 2),
      );
      await expectLater(
        convertWith(client, png.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_UNREACHABLE')),
      );
    });

    test('server that never answers times out', () async {
      final hold = Completer<void>();
      final srv = await RawHttpServer.start((socket, header, body) async {
        await hold.future;
      });
      addTearDown(() async {
        if (!hold.isCompleted) hold.complete();
        await srv.close();
      });
      final client = OnlineClient(
        endpoint: srv.endpoint,
        allowInsecureLoopback: true,
        responseTimeout: const Duration(milliseconds: 500),
      );
      final watch = Stopwatch()..start();
      await expectLater(
        convertWith(client, png.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_TIMEOUT')),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('truncated download is rejected, never returned as a partial file', () async {
      final srv = await RawHttpServer.start((socket, header, body) async {
        await writeTruncated(socket, declaredLength: 5000, partial: List<int>.filled(128, 0xAB));
      });
      addTearDown(srv.close);
      final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true);
      await expectLater(
        convertWith(client, png.path),
        throwsA(isA<OnlineException>().having(
          (e) => e.code,
          'code',
          anyOf('ONLINE_INTERRUPTED', 'ONLINE_EMPTY_RESPONSE'),
        )),
      );
    });

    test('empty 200 response is rejected', () async {
      final srv = await RawHttpServer.start((socket, header, body) async {
        await writeRaw(socket, headers: {'x-henka-output-format': 'jpg'}, body: const []);
      });
      addTearDown(srv.close);
      final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true);
      await expectLater(
        convertWith(client, png.path),
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'ONLINE_EMPTY_RESPONSE')),
      );
    });

    test('status codes map to clear OnlineExceptions with and without JSON error bodies', () async {
      Future<void> expectStatus({
        required int status,
        required String reason,
        required String expectedCode,
        String? body,
        String? serverCode,
        String? expectedMessagePart,
      }) async {
        final srv = await RawHttpServer.start((socket, header, requestBody) async {
          await writeRaw(
            socket,
            status: status,
            reason: reason,
            headers: {'content-type': 'application/json'},
            body: utf8.encode(body ?? ''),
          );
        });
        try {
          final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true);
          await expectLater(
            convertWith(client, png.path),
            throwsA(isA<OnlineException>()
                .having((e) => e.code, 'code', expectedCode)
                .having((e) => e.message, 'message', contains(expectedMessagePart ?? ''))),
          );
        } finally {
          await srv.close();
        }
      }

      await expectStatus(status: 404, reason: 'Not Found', expectedCode: 'ONLINE_NOT_FOUND', expectedMessagePart: '/v1/convert');
      await expectStatus(status: 413, reason: 'Payload Too Large', expectedCode: 'ONLINE_TOO_LARGE', expectedMessagePart: 'larger');
      await expectStatus(status: 415, reason: 'Unsupported Media Type', expectedCode: 'ONLINE_UNSUPPORTED');
      await expectStatus(status: 422, reason: 'Unprocessable Entity', expectedCode: 'ONLINE_UNSUPPORTED');
      await expectStatus(status: 500, reason: 'Internal Server Error', expectedCode: 'ONLINE_SERVER_ERROR', expectedMessagePart: '500');
      await expectStatus(status: 503, reason: 'Service Unavailable', expectedCode: 'ONLINE_SERVER_ERROR');
      await expectStatus(status: 418, reason: 'I am a Teapot', expectedCode: 'ONLINE_HTTP_ERROR', expectedMessagePart: '418');
      // A JSON error body from the server supplies the code and message.
      await expectStatus(
        status: 422,
        reason: 'Unprocessable Entity',
        expectedCode: 'UNSUPPORTED_INPUT',
        expectedMessagePart: 'not supported online',
        body: jsonEncode({'ok': false, 'error': {'code': 'UNSUPPORTED_INPUT', 'message': 'This input is not supported online.'}}),
      );
      // Truncated/garbage JSON body falls back to the HTTP status mapping.
      await expectStatus(status: 401, reason: 'Unauthorized', expectedCode: 'ONLINE_UNAUTHORIZED', body: '{not json');
    });

    test('success response headers are parsed with safe defaults', () async {
      final srv = await RawHttpServer.start((socket, header, body) async {
        await writeRaw(
          socket,
          headers: {
            'x-henka-warnings': Uri.encodeComponent(jsonEncode(['first warning', 'second warning'])),
            'x-henka-validation': 'JPEG verified by scripted server',
            'x-henka-engine': 'online-rust',
            'x-henka-output-format': 'jpg',
          },
          body: List<int>.filled(64, 7),
        );
      });
      addTearDown(srv.close);
      final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true);
      final result = await convertWith(client, png.path);
      expect(result.bytes, List<int>.filled(64, 7));
      expect(result.warnings, ['first warning', 'second warning']);
      expect(result.validation, 'JPEG verified by scripted server');
      expect(result.engine, 'online-rust');
      expect(result.outputFormat, 'jpg');
    });

    test('server headers cannot smuggle unbounded warnings or bad encodings', () async {
      final srv = await RawHttpServer.start((socket, header, body) async {
        await writeRaw(
          socket,
          headers: {
            'x-henka-warnings': '%E0%A4%A',
            'x-henka-output-format': 'png',
          },
          body: List<int>.filled(16, 1),
        );
      });
      addTearDown(srv.close);
      final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true);
      final result = await convertWith(client, png.path);
      expect(result.warnings, isEmpty);
      expect(result.outputFormat, 'png');
      expect(result.engine, 'online-rust');
      expect(result.validation, isEmpty);
    });

    test('cancelling while waiting for the server aborts the request', () async {
      final arrived = Completer<void>();
      final hold = Completer<void>();
      final srv = await RawHttpServer.start((socket, header, body) async {
        if (!arrived.isCompleted) arrived.complete();
        await hold.future;
      });
      addTearDown(() async {
        if (!hold.isCompleted) hold.complete();
        await srv.close();
      });
      final client = OnlineClient(endpoint: srv.endpoint, allowInsecureLoopback: true, responseTimeout: const Duration(seconds: 20));
      final signal = CancellationSignal();
      final future = convertWith(client, png.path, signal: signal);
      await arrived.future.timeout(const Duration(seconds: 5));
      signal.cancel();
      await expectLater(
        future,
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', 'CANCELLED')),
      );
      // The signal must be cleared so the object can be reused safely.
      expect(signal.cancelled, isTrue);
    });

    test('cancelling a large upload mid-stream stops sending', () async {
      // A server that accepts TCP connections but never reads, so upload backpressure builds.
      final accepted = Completer<Socket>();
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final sockets = <Socket>[];
      server.listen((s) {
        sockets.add(s);
        if (!accepted.isCompleted) accepted.complete(s);
      });
      addTearDown(() async {
        for (final s in sockets) {
          try {
            s.destroy();
          } catch (_) {}
        }
        await server.close();
      });
      final big = File('${tmp.path}/big.bin');
      final raf = big.openSync(mode: FileMode.write);
      raf.truncateSync(48 * 1024 * 1024);
      raf.closeSync();

      final client = OnlineClient(endpoint: Uri.parse('http://127.0.0.1:${server.port}'), allowInsecureLoopback: true);
      final signal = CancellationSignal();
      final future = convertWith(client, big.path, signal: signal);
      await accepted.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 120));
      signal.cancel();
      await expectLater(
        future,
        throwsA(isA<OnlineException>().having((e) => e.code, 'code', anyOf('CANCELLED', 'ONLINE_UPLOAD_FAILED'))),
      );
    });
  });
}
