import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../models.dart';

typedef _HenkaCallNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _HenkaCallDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _HenkaFreeNative = Void Function(Pointer<Utf8>);
typedef _HenkaFreeDart = void Function(Pointer<Utf8>);

class _Bindings {
  _Bindings(DynamicLibrary lib)
      : _call = lib.lookupFunction<_HenkaCallNative, _HenkaCallDart>('henka_ffi_call'),
        _free = lib.lookupFunction<_HenkaFreeNative, _HenkaFreeDart>('henka_ffi_free');

  final _HenkaCallDart _call;
  final _HenkaFreeDart _free;
}

_Bindings _openBindings(String? libraryPath) {
  final lib = DynamicLibrary.open(libraryPath ?? 'libhenka_core.so');
  return _Bindings(lib);
}

Map<String, dynamic> _callEnvelope(_Bindings bindings, String method, String requestJson) {
  final methodPtr = method.toNativeUtf8();
  final requestPtr = requestJson.toNativeUtf8();
  try {
    final responsePtr = bindings._call(methodPtr, requestPtr);
    if (responsePtr == nullptr) {
      return {
        'ok': false,
        'error': {'code': 'FFI_NULL_RESPONSE', 'message': 'Converter returned no response.'},
      };
    }
    try {
      final text = responsePtr.toDartString();
      final decoded = jsonDecode(text);
      if (decoded is Map<String, dynamic>) return decoded;
      return {
        'ok': false,
        'error': {'code': 'FFI_BAD_RESPONSE', 'message': 'Converter returned an unexpected response.'},
      };
    } finally {
      bindings._free(responsePtr);
    }
  } catch (error) {
    return {
      'ok': false,
      'error': {'code': 'FFI_ERROR', 'message': 'Converter call failed: $error'},
    };
  } finally {
    malloc.free(methodPtr);
    malloc.free(requestPtr);
  }
}

Map<String, dynamic> _callInIsolate(String? libraryPath, String method, String requestJson) {
  try {
    final bindings = _openBindings(libraryPath);
    return _callEnvelope(bindings, method, requestJson);
  } catch (error) {
    return {
      'ok': false,
      'error': {'code': 'FFI_UNAVAILABLE', 'message': 'Could not load the converter: $error'},
    };
  }
}

Map<String, dynamic> _unwrap(Map<String, dynamic> envelope) {
  if (envelope['ok'] == true) {
    final data = envelope['data'];
    if (data is Map<String, dynamic>) return data;
    return {'value': data};
  }
  final error = envelope['error'];
  if (error is Map) {
    throw CoreException(
      (error['code'] ?? 'FFI_ERROR').toString(),
      (error['message'] ?? 'Converter error.').toString(),
    );
  }
  throw const CoreException('FFI_ERROR', 'Converter returned an error.');
}

/// Dart-side handle to the Rust `henka-core` library through the C ABI.
///
/// Fast, non-blocking queries run synchronously through a cached handle. Conversions and
/// detections run inside a short-lived isolate so the UI isolate never blocks; the Rust
/// progress registry is process-global, so cancel/progress calls still reach the job.
class RustCore {
  RustCore({this.libraryPath});

  /// Tests point this at the host build (`rust/target/release/libhenka_core.so`).
  static String? libraryPathOverride;

  final String? libraryPath;
  _Bindings? _cached;

  String? get _path => libraryPath ?? libraryPathOverride;

  _Bindings get _bindings => _cached ??= _openBindings(_path);

  Map<String, dynamic> _callSync(String method, Map<String, dynamic> request) {
    final envelope = _callEnvelope(_bindings, method, jsonEncode(request));
    return _unwrap(envelope);
  }

  Future<Map<String, dynamic>> _callAsync(String method, Map<String, dynamic> request) async {
    final path = _path;
    final requestJson = jsonEncode(request);
    final envelope = await Isolate.run(() => _callInIsolate(path, method, requestJson));
    return _unwrap(envelope);
  }

  Map<String, dynamic> versionSync() => _callSync('version', const {});

  Map<String, dynamic> planSync({
    required String inputFormat,
    required String outputFormat,
    required bool animated,
    required bool lossless,
    required int pages,
    String? operation,
  }) =>
      _callSync('plan', {
        'inputFormat': inputFormat,
        'outputFormat': outputFormat,
        'animated': animated,
        'lossless': lossless,
        'pages': pages < 1 ? 1 : pages,
        'operation': ?operation,
      });

  List<PlanTarget> targetsForSync({
    required String inputFormat,
    required bool animated,
    required bool lossless,
    required int pages,
  }) {
    final data = _callSync('targets', {
      'inputFormat': inputFormat,
      'animated': animated,
      'lossless': lossless,
      'pages': pages < 1 ? 1 : pages,
    });
    final raw = data['targets'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((e) => PlanTarget.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<DetectedFile> detectAsync({required String path, required String displayName}) async {
    final data = await _callAsync('detect', {'path': path, 'displayName': displayName});
    return DetectedFile.fromJson(data);
  }

  Future<ConvertOutcome> convertAsync(Map<String, dynamic> request) async {
    final data = await _callAsync('convert', request);
    return ConvertOutcome.fromJson(data);
  }

  Future<Map<String, dynamic>> validateAsync({
    required String path,
    required String expectedFormat,
    required String displayName,
  }) =>
      _callAsync('validate', {
        'path': path,
        'expectedFormat': expectedFormat,
        'displayName': displayName,
      });

  Future<Map<String, dynamic>> prepareHtmlAsync({
    required String inputPath,
    required String inputFormat,
    required String displayName,
    required String outputHtmlPath,
  }) =>
      _callAsync('prepareHtml', {
        'inputPath': inputPath,
        'inputFormat': inputFormat,
        'displayName': displayName,
        'outputHtmlPath': outputHtmlPath,
      });

  Map<String, dynamic> mediaArgumentsSync(Map<String, dynamic> request) =>
      _callSync('mediaArguments', request);

  Map<String, dynamic> evaluateReleasesSync({
    required String currentVersion,
    required List<dynamic> releases,
  }) =>
      _callSync('evaluateReleases', {
        'currentVersion': currentVersion,
        'releases': releases,
      });

  String suggestedOutputNameSync({
    required String inputName,
    required String outputFormat,
    String extension = '',
  }) {
    final data = _callSync('suggestOutputName', {
      'inputName': inputName,
      'outputFormat': outputFormat,
      'extension': extension,
    });
    return (data['name'] ?? '').toString();
  }

  String sanitizeFileNameSync(String name, {String fallback = 'file'}) {
    final data = _callSync('sanitizeFileName', {'name': name, 'fallback': fallback});
    return (data['name'] ?? fallback).toString();
  }

  String baseNameSync(String name) {
    final data = _callSync('baseName', {'name': name});
    return (data['baseName'] ?? 'file').toString();
  }

  /// Atomically persists a validated JSON document in [dir] as `<name>.json`.
  void writeStoreSync({required String dir, required String name, required String json}) {
    _callSync('writeStore', {'dir': dir, 'name': name, 'json': json});
  }

  /// Reads `<dir>/<name>.json`, returning null when the file is absent or unreadable.
  String? readStoreSync({required String dir, required String name, int? maxBytes}) {
    final data = _callSync('readStore', {
      'dir': dir,
      'name': name,
      'maxBytes': ?maxBytes,
    });
    if (data['found'] != true) return null;
    return (data['text'] ?? '').toString();
  }

  /// Removes a file or directory strictly inside [root]. Returns true when something was removed.
  bool removeCachePathSync({required String root, required String path}) {
    final data = _callSync('removeCachePath', {'root': root, 'path': path});
    return data['removed'] == true;
  }

  int dirSizeSync(String path) {
    final data = _callSync('dirSize', {'path': path});
    return (data['bytes'] as num?)?.toInt() ?? 0;
  }

  Map<String, dynamic> listArchiveSync({
    required String path,
    required String displayName,
    int limit = 200,
  }) =>
      _callSync('listArchive', {'path': path, 'displayName': displayName, 'limit': limit});

  void cancelSync(String jobId) {
    try {
      _callSync('cancel', {'jobId': jobId});
    } catch (_) {
      // Cancellation is best-effort; the job may already have finished.
    }
  }

  CoreProgress progressSync(String jobId) {
    try {
      return CoreProgress.fromJson(_callSync('progress', {'jobId': jobId}));
    } catch (_) {
      return CoreProgress.idle(jobId);
    }
  }
}
