import 'package:flutter/services.dart';

import '../models.dart';

class PlatformInfo {
  const PlatformInfo({required this.abis, required this.sdkInt, required this.mediaPackaged});
  final List<String> abis;
  final int sdkInt;
  final bool mediaPackaged;

  factory PlatformInfo.fromJson(Map<String, dynamic> json) => PlatformInfo(
        abis: (json['abis'] as List?)?.map((e) => e.toString()).toList() ?? const [],
        sdkInt: (json['sdkInt'] as num?)?.toInt() ?? 0,
        mediaPackaged: json['mediaPackaged'] == true,
      );

  String get primaryAbi => abis.isEmpty ? 'unknown' : abis.first;
}

class DevicePaths {
  const DevicePaths({required this.filesDir, required this.cacheDir});
  final String filesDir;
  final String cacheDir;
}

/// Dart side of the Kotlin platform channel. SAF picking/saving, sharing, FFmpegKit,
/// WebView printing and HEIC decoding are Android-platform glue hosted by MainActivity.
class PlatformBridge {
  PlatformBridge({MethodChannel? channel}) : _channel = channel ?? const MethodChannel('henka/platform');

  final MethodChannel _channel;

  Future<Map<String, dynamic>> _invokeMap(String method, [dynamic arguments]) async {
    final result = await _channel.invokeMethod<dynamic>(method, arguments);
    if (result is Map) return Map<String, dynamic>.from(result);
    return <String, dynamic>{};
  }

  Future<DevicePaths> getPaths() async {
    final map = await _invokeMap('getPaths');
    return DevicePaths(
      filesDir: (map['filesDir'] ?? '').toString(),
      cacheDir: (map['cacheDir'] ?? '').toString(),
    );
  }

  Future<PlatformInfo> getDeviceInfo() async {
    final map = await _invokeMap('getDeviceInfo');
    return PlatformInfo.fromJson(map);
  }

  Future<List<PickedFile>> pickFiles({required List<String> mimes, bool multiple = true}) async {
    final result = await _channel.invokeMethod<dynamic>('pickFiles', {
      'mimes': mimes,
      'multiple': multiple,
    });
    if (result is! List) return const [];
    return result
        .whereType<Map>()
        .map((e) => PickedFile.fromJson(Map<String, dynamic>.from(e)))
        .where((e) => e.uri.isNotEmpty)
        .toList();
  }

  Future<Map<String, dynamic>> stageInput({required String uri, required String name}) =>
      _invokeMap('stageInput', {'uri': uri, 'name': name});

  Future<void> deletePath(String path) async {
    if (path.isEmpty) return;
    try {
      await _channel.invokeMethod<void>('deletePath', {'path': path});
    } catch (_) {
      // Best-effort cache cleanup.
    }
  }

  Future<Map<String, dynamic>> runPlatformEngine(Map<String, dynamic> request) =>
      _invokeMap('runPlatformEngine', request);

  Future<Map<String, dynamic>> platformProgress(String jobId) =>
      _invokeMap('platformProgress', {'jobId': jobId});

  /// Plays a very short system tone and/or haptic tap. Android mutes tones in silent mode.
  Future<void> feedback({required String kind, required bool sound, required bool haptics}) async {
    if (!sound && !haptics) return;
    await _channel.invokeMethod<void>('feedback', {
      'kind': kind,
      'sound': sound,
      'haptics': haptics,
    });
  }

  Future<void> cancelPlatformJob(String jobId) async {
    try {
      await _channel.invokeMethod<void>('cancelPlatformJob', {'jobId': jobId});
    } catch (_) {}
  }

  Future<SaveResult?> saveFile({required String path, required String suggestedName, required String mime}) async {
    final result = await _channel.invokeMethod<dynamic>('saveFile', {
      'path': path,
      'suggestedName': suggestedName,
      'mime': mime,
    });
    if (result is Map && result['uri'] != null) {
      return SaveResult.fromJson(Map<String, dynamic>.from(result));
    }
    return null;
  }

  Future<SaveResult?> saveDirectory({required String path, required String suggestedName}) async {
    final result = await _channel.invokeMethod<dynamic>('saveDirectory', {
      'path': path,
      'suggestedName': suggestedName,
    });
    if (result is Map && result['uri'] != null) {
      return SaveResult.fromJson(Map<String, dynamic>.from(result));
    }
    return null;
  }

  Future<bool> shareFile({required String path, required String mime, required String title}) async {
    final result = await _channel.invokeMethod<dynamic>('shareFile', {
      'path': path,
      'mime': mime,
      'title': title,
    });
    return result == true;
  }

  Future<bool> openFile({required String path, required String mime}) async {
    final result = await _channel.invokeMethod<dynamic>('openFile', {'path': path, 'mime': mime});
    return result == true;
  }

  Future<bool> openSavedUri({required String uri, required String mime}) async {
    final result = await _channel.invokeMethod<dynamic>('openSavedUri', {'uri': uri, 'mime': mime});
    return result == true;
  }

  /// Opens an HTTPS link in the phone's browser. The host activity rejects non-HTTPS URLs.
  Future<bool> openUrl(String url) async {
    final result = await _channel.invokeMethod<dynamic>('openUrl', {'url': url});
    return result == true;
  }
}
