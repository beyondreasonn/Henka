import 'dart:math';

/// Core data models shared by the Flutter UI, the Rust FFI bridge and persistence.
/// This file deliberately has no Flutter imports so pure Dart tests can use it.

class CoreError {
  const CoreError(this.code, this.message);
  final String code;
  final String message;

  factory CoreError.fromJson(Map<String, dynamic>? json) => CoreError(
        (json?['code'] ?? 'ERROR').toString(),
        (json?['message'] ?? 'Unknown error').toString(),
      );

  String get display => message.trim().isEmpty ? code : message;
}

class CoreException implements Exception {
  const CoreException(this.code, this.message);
  final String code;
  final String message;

  @override
  String toString() => '$code: $message';
}

List<String> _stringList(dynamic value) {
  if (value is List) {
    return value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList();
  }
  return const <String>[];
}

int _intValue(dynamic value, [int fallback = 0]) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

class DetectedFile {
  const DetectedFile({
    required this.format,
    required this.label,
    required this.category,
    required this.mime,
    required this.confidence,
    required this.sizeBytes,
    required this.supported,
    required this.animated,
    required this.pages,
    required this.warnings,
    required this.limitations,
  });

  final String format;
  final String label;
  final String category;
  final String mime;
  final String confidence;
  final int sizeBytes;
  final bool supported;
  final bool animated;
  final int pages;
  final List<String> warnings;
  final List<String> limitations;

  factory DetectedFile.fromJson(Map<String, dynamic> json) => DetectedFile(
        format: (json['format'] ?? 'unknown').toString(),
        label: (json['label'] ?? 'Unknown').toString(),
        category: (json['category'] ?? 'unsupported').toString(),
        mime: (json['mime'] ?? 'application/octet-stream').toString(),
        confidence: (json['confidence'] ?? 'low').toString(),
        sizeBytes: _intValue(json['sizeBytes']),
        supported: json['supported'] == true,
        animated: json['animated'] == true,
        pages: max(1, _intValue(json['pages'], 1)),
        warnings: _stringList(json['warnings']),
        limitations: _stringList(json['limitations']),
      );

  Map<String, dynamic> toJson() => {
        'format': format,
        'label': label,
        'category': category,
        'mime': mime,
        'confidence': confidence,
        'sizeBytes': sizeBytes,
        'supported': supported,
        'animated': animated,
        'pages': pages,
        'warnings': warnings,
        'limitations': limitations,
      };
}

class PlanTarget {
  const PlanTarget({
    required this.outputFormat,
    required this.outputLabel,
    required this.outputExtension,
    required this.engine,
    required this.reason,
    required this.limitations,
  });

  final String outputFormat;
  final String outputLabel;
  final String outputExtension;
  final String engine;
  final String reason;
  final List<String> limitations;

  factory PlanTarget.fromJson(Map<String, dynamic> json) => PlanTarget(
        outputFormat: (json['outputFormat'] ?? '').toString(),
        outputLabel: (json['outputLabel'] ?? '').toString(),
        outputExtension: (json['outputExtension'] ?? '').toString(),
        engine: (json['engine'] ?? 'none').toString(),
        reason: (json['reason'] ?? '').toString(),
        limitations: _stringList(json['limitations']),
      );

  Map<String, dynamic> toJson() => {
        'outputFormat': outputFormat,
        'outputLabel': outputLabel,
        'outputExtension': outputExtension,
        'engine': engine,
        'reason': reason,
        'limitations': limitations,
      };
}

class PlanResult {
  const PlanResult({
    required this.supported,
    required this.inputFormat,
    required this.outputFormat,
    required this.outputLabel,
    required this.outputExtension,
    required this.category,
    required this.engine,
    required this.reason,
    required this.limitations,
  });

  final bool supported;
  final String inputFormat;
  final String outputFormat;
  final String outputLabel;
  final String outputExtension;
  final String category;
  final String engine;
  final String reason;
  final List<String> limitations;

  factory PlanResult.fromJson(Map<String, dynamic> json) => PlanResult(
        supported: json['supported'] == true,
        inputFormat: (json['inputFormat'] ?? '').toString(),
        outputFormat: (json['outputFormat'] ?? '').toString(),
        outputLabel: (json['outputLabel'] ?? '').toString(),
        outputExtension: (json['outputExtension'] ?? '').toString(),
        category: (json['category'] ?? 'unsupported').toString(),
        engine: (json['engine'] ?? 'none').toString(),
        reason: (json['reason'] ?? '').toString(),
        limitations: _stringList(json['limitations']),
      );

  factory PlanResult.fromJsonSafe(Map<String, dynamic>? json) {
    if (json == null) return PlanResult.unsupported('Henka could not plan this conversion.');
    return PlanResult.fromJson(json);
  }

  factory PlanResult.unsupported(String reason) => PlanResult(
        supported: false,
        inputFormat: '',
        outputFormat: '',
        outputLabel: '',
        outputExtension: '',
        category: 'unsupported',
        engine: 'none',
        reason: reason,
        limitations: const [],
      );
}

class ConvertOutcome {
  const ConvertOutcome({
    required this.success,
    required this.error,
    required this.outputPath,
    required this.outputFormat,
    required this.outputBytes,
    required this.warnings,
    required this.validation,
  });

  final bool success;
  final CoreError? error;
  final String outputPath;
  final String outputFormat;
  final int outputBytes;
  final List<String> warnings;
  final String validation;

  factory ConvertOutcome.fromJson(Map<String, dynamic> json) => ConvertOutcome(
        success: json['success'] == true,
        error: json['error'] == null ? null : CoreError.fromJson(Map<String, dynamic>.from(json['error'] as Map)),
        outputPath: (json['outputPath'] ?? '').toString(),
        outputFormat: (json['outputFormat'] ?? '').toString(),
        outputBytes: _intValue(json['outputBytes']),
        warnings: _stringList(json['warnings']),
        validation: (json['validation'] ?? '').toString(),
      );
}

class CoreProgress {
  const CoreProgress({
    required this.jobId,
    required this.percent,
    required this.stage,
    required this.active,
    required this.cancelled,
  });

  final String jobId;
  final int percent;
  final String stage;
  final bool active;
  final bool cancelled;

  factory CoreProgress.fromJson(Map<String, dynamic> json) => CoreProgress(
        jobId: (json['jobId'] ?? '').toString(),
        percent: _intValue(json['percent']).clamp(0, 100),
        stage: (json['stage'] ?? 'Working').toString(),
        active: json['active'] == true,
        cancelled: json['cancelled'] == true,
      );

  static CoreProgress idle(String jobId) => CoreProgress(
        jobId: jobId,
        percent: 0,
        stage: 'Queued',
        active: false,
        cancelled: false,
      );
}

/// Conversion options mirroring the Rust `Settings` struct. Passwords are never persisted.
class ConvertSettings {
  const ConvertSettings({
    this.quality,
    this.lossless,
    this.maxWidth,
    this.maxHeight,
    this.background,
    this.keepMetadata,
    this.bitrateKbps,
    this.sampleRate,
    this.channels,
    this.videoCodec,
    this.audioCodec,
    this.width,
    this.height,
    this.fps,
    this.compressionLevel,
    this.password,
    this.pageSize,
    this.orientation,
  });

  final int? quality;
  final bool? lossless;
  final int? maxWidth;
  final int? maxHeight;
  final String? background;
  final bool? keepMetadata;
  final int? bitrateKbps;
  final int? sampleRate;
  final int? channels;
  final String? videoCodec;
  final String? audioCodec;
  final int? width;
  final int? height;
  final int? fps;
  final int? compressionLevel;
  final String? password;
  final String? pageSize;
  final String? orientation;

  ConvertSettings copyWith({
    int? quality,
    int? maxWidth,
    int? maxHeight,
    bool clearMaxWidth = false,
    bool clearMaxHeight = false,
    String? background,
    int? bitrateKbps,
    int? sampleRate,
    bool clearSampleRate = false,
    bool clearBitrate = false,
    int? channels,
    bool clearChannels = false,
    String? videoCodec,
    int? width,
    int? height,
    int? fps,
    bool clearWidth = false,
    bool clearHeight = false,
    bool clearFps = false,
    int? compressionLevel,
    String? password,
    String? pageSize,
    String? orientation,
  }) {
    return ConvertSettings(
      quality: quality ?? this.quality,
      lossless: lossless,
      maxWidth: clearMaxWidth ? null : (maxWidth ?? this.maxWidth),
      maxHeight: clearMaxHeight ? null : (maxHeight ?? this.maxHeight),
      background: background ?? this.background,
      keepMetadata: keepMetadata,
      bitrateKbps: clearBitrate ? null : (bitrateKbps ?? this.bitrateKbps),
      sampleRate: clearSampleRate ? null : (sampleRate ?? this.sampleRate),
      channels: clearChannels ? null : (channels ?? this.channels),
      videoCodec: videoCodec ?? this.videoCodec,
      audioCodec: audioCodec,
      width: clearWidth ? null : (width ?? this.width),
      height: clearHeight ? null : (height ?? this.height),
      fps: clearFps ? null : (fps ?? this.fps),
      compressionLevel: compressionLevel ?? this.compressionLevel,
      password: password ?? this.password,
      pageSize: pageSize ?? this.pageSize,
      orientation: orientation ?? this.orientation,
    );
  }

  ConvertSettings withLossless(bool value) => ConvertSettings(
        quality: quality,
        lossless: value,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        background: background,
        keepMetadata: keepMetadata,
        bitrateKbps: bitrateKbps,
        sampleRate: sampleRate,
        channels: channels,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        width: width,
        height: height,
        fps: fps,
        compressionLevel: compressionLevel,
        password: password,
        pageSize: pageSize,
        orientation: orientation,
      );

  ConvertSettings withPassword(String? value) => ConvertSettings(
        quality: quality,
        lossless: lossless,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
        background: background,
        keepMetadata: keepMetadata,
        bitrateKbps: bitrateKbps,
        sampleRate: sampleRate,
        channels: channels,
        videoCodec: videoCodec,
        audioCodec: audioCodec,
        width: width,
        height: height,
        fps: fps,
        compressionLevel: compressionLevel,
        password: value,
        pageSize: pageSize,
        orientation: orientation,
      );

  /// Apply a saved preset, replacing the option knobs it owns while keeping unrelated
  /// inputs (such as the transparency background) untouched.
  ConvertSettings withPreset(ConversionPreset preset) => ConvertSettings(
        quality: preset.quality ?? 88,
        lossless: preset.lossless ?? false,
        maxWidth: preset.maxEdge,
        maxHeight: preset.maxEdge,
        background: background ?? '#FFFFFF',
        bitrateKbps: preset.bitrateKbps,
        width: preset.width,
        height: preset.height,
        pageSize: preset.pageSize ?? 'a4',
        orientation: preset.orientation ?? 'portrait',
      );

  /// JSON in the shape Rust `Settings` expects. Password is omitted unless explicitly requested.
  Map<String, dynamic> toJson({bool includePassword = false}) {
    final out = <String, dynamic>{};
    if (quality != null) out['quality'] = quality!.clamp(1, 100);
    if (lossless != null) out['lossless'] = lossless;
    if (maxWidth != null && maxWidth! > 0) out['maxWidth'] = maxWidth;
    if (maxHeight != null && maxHeight! > 0) out['maxHeight'] = maxHeight;
    if (background != null && background!.isNotEmpty) out['background'] = background;
    if (keepMetadata != null) out['keepMetadata'] = keepMetadata;
    if (bitrateKbps != null && bitrateKbps! > 0) out['bitrateKbps'] = bitrateKbps;
    if (sampleRate != null && sampleRate! > 0) out['sampleRate'] = sampleRate;
    if (channels != null && channels! > 0) out['channels'] = channels;
    if (videoCodec != null && videoCodec!.isNotEmpty) out['videoCodec'] = videoCodec;
    if (audioCodec != null && audioCodec!.isNotEmpty) out['audioCodec'] = audioCodec;
    if (width != null && width! > 0) out['width'] = width;
    if (height != null && height! > 0) out['height'] = height;
    if (fps != null && fps! > 0) out['fps'] = fps;
    if (compressionLevel != null) out['compressionLevel'] = compressionLevel!.clamp(0, 9);
    if (includePassword && password != null && password!.isNotEmpty) {
      out['password'] = password;
    }
    if (pageSize != null && pageSize!.isNotEmpty) out['pageSize'] = pageSize;
    if (orientation != null && orientation!.isNotEmpty) out['orientation'] = orientation;
    return out;
  }

  static int? _optInt(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value == null) return null;
    return _intValue(value);
  }

  static String? _optString(Map<String, dynamic> json, String key) {
    final value = json[key];
    if (value == null) return null;
    final text = value.toString();
    return text.isEmpty ? null : text;
  }

  factory ConvertSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ConvertSettings();
    final losslessValue = json['lossless'];
    final keepValue = json['keepMetadata'];
    return ConvertSettings(
      quality: _optInt(json, 'quality'),
      lossless: losslessValue is bool ? losslessValue : null,
      maxWidth: _optInt(json, 'maxWidth'),
      maxHeight: _optInt(json, 'maxHeight'),
      background: _optString(json, 'background'),
      keepMetadata: keepValue is bool ? keepValue : null,
      bitrateKbps: _optInt(json, 'bitrateKbps'),
      sampleRate: _optInt(json, 'sampleRate'),
      channels: _optInt(json, 'channels'),
      videoCodec: _optString(json, 'videoCodec'),
      audioCodec: _optString(json, 'audioCodec'),
      width: _optInt(json, 'width'),
      height: _optInt(json, 'height'),
      fps: _optInt(json, 'fps'),
      compressionLevel: _optInt(json, 'compressionLevel'),
      pageSize: _optString(json, 'pageSize'),
      orientation: _optString(json, 'orientation'),
    );
  }
}

class JobStatus {
  static const queued = 'queued';
  static const running = 'running';
  static const done = 'done';
  static const failed = 'failed';
  static const cancelled = 'cancelled';

  static bool isFinished(String status) =>
      status == done || status == failed || status == cancelled;

  static bool isActive(String status) => status == queued || status == running;
}

String newId(String prefix) {
  final rand = Random.secure();
  final suffix = List.generate(8, (_) => rand.nextInt(16).toRadixString(16)).join();
  return '$prefix-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-$suffix';
}

class ConvertJob {
  ConvertJob({
    required this.id,
    required this.inputUri,
    required this.inputName,
    this.stagedInputPath,
    required this.inputFormat,
    required this.inputLabel,
    required this.category,
    required this.outputFormat,
    required this.outputLabel,
    required this.outputExtension,
    required this.outputName,
    required this.animated,
    required this.pages,
    this.inputBytes = 0,
    required this.settings,
    this.operation,
    this.online = false,
    this.status = JobStatus.queued,
    this.progress = 0,
    this.stage = 'Queued',
    this.warnings = const [],
    this.errorCode,
    this.errorMessage,
    this.validation,
    this.outputBytes = 0,
    this.outputPath,
    this.engine,
    required this.createdAt,
    this.finishedAt,
    this.savedUri,
    this.savedName,
  });

  final String id;
  final String inputUri;
  final String inputName;
  String? stagedInputPath;
  final String inputFormat;
  final String inputLabel;
  final String category;
  final String outputFormat;
  final String outputLabel;
  final String outputExtension;
  String outputName;
  final bool animated;
  final int pages;
  final int inputBytes;
  final ConvertSettings settings;
  final String? operation;
  final bool online;
  String status;
  int progress;
  String stage;
  List<String> warnings;
  String? errorCode;
  String? errorMessage;
  String? validation;
  int outputBytes;
  String? outputPath;
  String? engine;
  final int createdAt;
  int? finishedAt;
  String? savedUri;
  String? savedName;

  bool get isExtract => operation == 'extract' || outputFormat == 'extract';

  int get inputBytesHint => inputBytes;

  Map<String, dynamic> toJson() => {
        'id': id,
        'inputUri': inputUri,
        'inputName': inputName,
        if (stagedInputPath != null) 'stagedInputPath': stagedInputPath,
        'inputFormat': inputFormat,
        'inputLabel': inputLabel,
        'category': category,
        'outputFormat': outputFormat,
        'outputLabel': outputLabel,
        'outputExtension': outputExtension,
        'outputName': outputName,
        'animated': animated,
        'pages': pages,
        'inputBytes': inputBytes,
        // Password is deliberately excluded from persistence.
        'settings': settings.toJson(includePassword: false),
        if (operation != null) 'operation': operation,
        'online': online,
        'status': status,
        'progress': progress,
        'stage': stage,
        'warnings': warnings,
        if (errorCode != null) 'errorCode': errorCode,
        if (errorMessage != null) 'errorMessage': errorMessage,
        if (validation != null) 'validation': validation,
        'outputBytes': outputBytes,
        if (outputPath != null) 'outputPath': outputPath,
        if (engine != null) 'engine': engine,
        'createdAt': createdAt,
        if (finishedAt != null) 'finishedAt': finishedAt,
        if (savedUri != null) 'savedUri': savedUri,
        if (savedName != null) 'savedName': savedName,
      };

  factory ConvertJob.fromJson(Map<String, dynamic> json) => ConvertJob(
        id: (json['id'] ?? newId('job')).toString(),
        inputUri: (json['inputUri'] ?? '').toString(),
        inputName: (json['inputName'] ?? 'file').toString(),
        stagedInputPath: _optString(json, 'stagedInputPath'),
        inputFormat: (json['inputFormat'] ?? 'unknown').toString(),
        inputLabel: (json['inputLabel'] ?? 'Unknown').toString(),
        category: (json['category'] ?? 'unsupported').toString(),
        outputFormat: (json['outputFormat'] ?? '').toString(),
        outputLabel: (json['outputLabel'] ?? '').toString(),
        outputExtension: (json['outputExtension'] ?? '').toString(),
        outputName: (json['outputName'] ?? '').toString(),
        animated: json['animated'] == true,
        pages: max(1, _intValue(json['pages'], 1)),
        inputBytes: _intValue(json['inputBytes']),
        settings: ConvertSettings.fromJson(
          json['settings'] == null ? null : Map<String, dynamic>.from(json['settings'] as Map),
        ),
        operation: _optString(json, 'operation'),
        online: json['online'] == true,
        status: (json['status'] ?? JobStatus.queued).toString(),
        progress: _intValue(json['progress']).clamp(0, 100),
        stage: (json['stage'] ?? 'Queued').toString(),
        warnings: _stringList(json['warnings']),
        errorCode: _optString(json, 'errorCode'),
        errorMessage: _optString(json, 'errorMessage'),
        validation: _optString(json, 'validation'),
        outputBytes: _intValue(json['outputBytes']),
        outputPath: _optString(json, 'outputPath'),
        engine: _optString(json, 'engine'),
        createdAt: _intValue(json['createdAt'], DateTime.now().millisecondsSinceEpoch),
        finishedAt: json['finishedAt'] == null ? null : _intValue(json['finishedAt']),
        savedUri: _optString(json, 'savedUri'),
        savedName: _optString(json, 'savedName'),
      );
}

class HistoryRecord {
  HistoryRecord({
    required this.id,
    required this.inputName,
    required this.inputFormat,
    required this.inputLabel,
    required this.category,
    required this.outputFormat,
    required this.outputLabel,
    required this.outputName,
    this.operation,
    required this.status,
    required this.outputBytes,
    this.inputBytes = 0,
    this.outputPath,
    this.engine,
    this.validation,
    this.warnings = const [],
    this.errorCode,
    this.errorMessage,
    this.online = false,
    required this.createdAt,
    required this.finishedAt,
    this.savedUri,
    this.savedName,
  });

  final String id;
  final String inputName;
  final String inputFormat;
  final String inputLabel;
  final String category;
  final String outputFormat;
  final String outputLabel;
  String outputName;
  final String? operation;
  final String status;
  final int outputBytes;
  final int inputBytes;
  String? outputPath;
  final String? engine;
  final String? validation;
  final List<String> warnings;
  final String? errorCode;
  final String? errorMessage;
  final bool online;
  final int createdAt;
  int finishedAt;
  String? savedUri;
  String? savedName;

  bool get isExtract => operation == 'extract' || outputFormat == 'extract';

  factory HistoryRecord.fromJob(ConvertJob job) => HistoryRecord(
        id: job.id,
        inputName: job.inputName,
        inputFormat: job.inputFormat,
        inputLabel: job.inputLabel,
        category: job.category,
        outputFormat: job.outputFormat,
        outputLabel: job.outputLabel,
        outputName: job.outputName,
        operation: job.operation,
        status: job.status,
        outputBytes: job.outputBytes,
        inputBytes: job.inputBytes,
        outputPath: job.outputPath,
        engine: job.engine,
        validation: job.validation,
        warnings: List<String>.from(job.warnings),
        errorCode: job.errorCode,
        errorMessage: job.errorMessage,
        online: job.online,
        createdAt: job.createdAt,
        finishedAt: job.finishedAt ?? DateTime.now().millisecondsSinceEpoch,
        savedUri: job.savedUri,
        savedName: job.savedName,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'inputName': inputName,
        'inputFormat': inputFormat,
        'inputLabel': inputLabel,
        'category': category,
        'outputFormat': outputFormat,
        'outputLabel': outputLabel,
        'outputName': outputName,
        if (operation != null) 'operation': operation,
        'status': status,
        'outputBytes': outputBytes,
        'inputBytes': inputBytes,
        if (outputPath != null) 'outputPath': outputPath,
        if (engine != null) 'engine': engine,
        if (validation != null) 'validation': validation,
        'warnings': warnings,
        if (errorCode != null) 'errorCode': errorCode,
        if (errorMessage != null) 'errorMessage': errorMessage,
        'online': online,
        'createdAt': createdAt,
        'finishedAt': finishedAt,
        if (savedUri != null) 'savedUri': savedUri,
        if (savedName != null) 'savedName': savedName,
      };

  factory HistoryRecord.fromJson(Map<String, dynamic> json) => HistoryRecord(
        id: (json['id'] ?? newId('hist')).toString(),
        inputName: (json['inputName'] ?? 'file').toString(),
        inputFormat: (json['inputFormat'] ?? 'unknown').toString(),
        inputLabel: (json['inputLabel'] ?? 'Unknown').toString(),
        category: (json['category'] ?? 'unsupported').toString(),
        outputFormat: (json['outputFormat'] ?? '').toString(),
        outputLabel: (json['outputLabel'] ?? '').toString(),
        outputName: (json['outputName'] ?? '').toString(),
        operation: _optString(json, 'operation'),
        status: (json['status'] ?? JobStatus.failed).toString(),
        outputBytes: _intValue(json['outputBytes']),
        inputBytes: _intValue(json['inputBytes']),
        outputPath: _optString(json, 'outputPath'),
        engine: _optString(json, 'engine'),
        validation: _optString(json, 'validation'),
        warnings: _stringList(json['warnings']),
        errorCode: _optString(json, 'errorCode'),
        errorMessage: _optString(json, 'errorMessage'),
        online: json['online'] == true,
        createdAt: _intValue(json['createdAt'], DateTime.now().millisecondsSinceEpoch),
        finishedAt: _intValue(json['finishedAt'], DateTime.now().millisecondsSinceEpoch),
        savedUri: _optString(json, 'savedUri'),
        savedName: _optString(json, 'savedName'),
      );
}

String? _optString(Map<String, dynamic> json, String key) {
  final value = json[key];
  if (value == null) return null;
  final text = value.toString();
  return text.isEmpty ? null : text;
}

/// A saved set of conversion options for one target format. Presets are optional shortcuts:
/// they never change which conversions are supported, only the quality/size knobs below.
class ConversionPreset {
  const ConversionPreset({
    required this.id,
    required this.name,
    required this.targetFormat,
    this.quality,
    this.lossless,
    this.maxEdge,
    this.bitrateKbps,
    this.width,
    this.height,
    this.pageSize,
    this.orientation,
  });

  final String id;
  final String name;
  final String targetFormat;
  final int? quality;
  final bool? lossless;

  /// Image long-edge bound in pixels (never upscales).
  final int? maxEdge;
  final int? bitrateKbps;

  /// Video bounding box in pixels.
  final int? width;
  final int? height;
  final String? pageSize;
  final String? orientation;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'targetFormat': targetFormat,
        if (quality != null) 'quality': quality,
        if (lossless != null) 'lossless': lossless,
        if (maxEdge != null) 'maxEdge': maxEdge,
        if (bitrateKbps != null) 'bitrateKbps': bitrateKbps,
        if (width != null) 'width': width,
        if (height != null) 'height': height,
        if (pageSize != null) 'pageSize': pageSize,
        if (orientation != null) 'orientation': orientation,
      };

  factory ConversionPreset.fromJson(Map<String, dynamic> json) {
    int? intIn(Map<String, dynamic> m, String key, int min, int max) {
      final v = m[key];
      if (v is! num) return null;
      final n = v.toInt();
      return n < min || n > max ? null : n;
    }

    final format = (json['targetFormat'] ?? '').toString();
    final rawName = (json['name'] ?? '').toString().trim();
    final name = rawName.length > 32 ? rawName.substring(0, 32) : rawName;
    final lossless = json['lossless'];
    final pageSize = json['pageSize'] is String && const ['a4', 'letter'].contains(json['pageSize']) ? json['pageSize'] as String : null;
    final orientation =
        json['orientation'] is String && const ['portrait', 'landscape'].contains(json['orientation']) ? json['orientation'] as String : null;
    return ConversionPreset(
      id: (json['id'] ?? '').toString().isEmpty ? newId('preset') : json['id'].toString(),
      name: name.isEmpty ? 'Preset' : name,
      targetFormat: format,
      quality: intIn(json, 'quality', 1, 100),
      lossless: lossless is bool ? lossless : null,
      maxEdge: intIn(json, 'maxEdge', 64, 8192),
      bitrateKbps: intIn(json, 'bitrateKbps', 16, 510),
      width: intIn(json, 'width', 64, 8192),
      height: intIn(json, 'height', 64, 8192),
      pageSize: pageSize,
      orientation: orientation,
    );
  }

  static const Set<String> allowedFormats = {
    'jpg', 'png', 'webp', 'bmp', 'gif', 'tiff', 'ico', 'pdf', 'html', 'txt', 'csv', 'xlsx',
    'mp3', 'wav', 'flac', 'm4a', 'ogg', 'opus', 'mp4', 'webm', 'mkv', 'zip', 'tar', 'tgz',
  };

  bool get isValid => allowedFormats.contains(targetFormat) && name.trim().isNotEmpty;
}

class AppSettings {
  const AppSettings({
    this.onlineEnabled = false,
    this.onlineEndpoint = '',
    this.onlineToken = '',
    this.themeMode = 'system',
    this.soundEnabled = true,
    this.hapticsEnabled = true,
    this.favoriteFormats = const <String>[],
    this.presets = const <ConversionPreset>[],
  });

  final bool onlineEnabled;
  final String onlineEndpoint;
  final String onlineToken;
  final String themeMode;
  final bool soundEnabled;
  final bool hapticsEnabled;
  final List<String> favoriteFormats;
  final List<ConversionPreset> presets;

  static const int maxPresets = 20;

  AppSettings copyWith({
    bool? onlineEnabled,
    String? onlineEndpoint,
    String? onlineToken,
    String? themeMode,
    bool? soundEnabled,
    bool? hapticsEnabled,
    List<String>? favoriteFormats,
    List<ConversionPreset>? presets,
  }) =>
      AppSettings(
        onlineEnabled: onlineEnabled ?? this.onlineEnabled,
        onlineEndpoint: onlineEndpoint ?? this.onlineEndpoint,
        onlineToken: onlineToken ?? this.onlineToken,
        themeMode: themeMode ?? this.themeMode,
        soundEnabled: soundEnabled ?? this.soundEnabled,
        hapticsEnabled: hapticsEnabled ?? this.hapticsEnabled,
        favoriteFormats: favoriteFormats ?? this.favoriteFormats,
        presets: presets ?? this.presets,
      );

  Map<String, dynamic> toJson() => {
        'onlineEnabled': onlineEnabled,
        'onlineEndpoint': onlineEndpoint,
        'onlineToken': onlineToken,
        'themeMode': themeMode,
        'soundEnabled': soundEnabled,
        'hapticsEnabled': hapticsEnabled,
        'favoriteFormats': favoriteFormats,
        if (presets.isNotEmpty) 'presets': presets.map((p) => p.toJson()).toList(),
      };

  factory AppSettings.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const AppSettings();
    final mode = (json['themeMode'] ?? 'system').toString();
    final favorites = <String>[];
    final rawFavorites = json['favoriteFormats'];
    if (rawFavorites is List) {
      for (final item in rawFavorites) {
        final format = item.toString();
        if (FormatCatalog.favoriteFormats.contains(format) && !favorites.contains(format)) {
          favorites.add(format);
        }
        if (favorites.length >= FormatCatalog.maxFavoriteFormats) break;
      }
    }
    final presets = <ConversionPreset>[];
    final rawPresets = json['presets'];
    if (rawPresets is List) {
      for (final item in rawPresets) {
        if (item is! Map) continue;
        try {
          final preset = ConversionPreset.fromJson(Map<String, dynamic>.from(item));
          if (preset.isValid && !presets.any((p) => p.name.toLowerCase() == preset.name.toLowerCase())) {
            presets.add(preset);
          }
        } catch (_) {}
        if (presets.length >= maxPresets) break;
      }
    }
    return AppSettings(
      onlineEnabled: json['onlineEnabled'] == true,
      onlineEndpoint: (json['onlineEndpoint'] ?? '').toString(),
      onlineToken: (json['onlineToken'] ?? '').toString(),
      themeMode: const ['system', 'light', 'dark'].contains(mode) ? mode : 'system',
      soundEnabled: json['soundEnabled'] is bool ? json['soundEnabled'] as bool : true,
      hapticsEnabled: json['hapticsEnabled'] is bool ? json['hapticsEnabled'] as bool : true,
      favoriteFormats: List<String>.unmodifiable(favorites),
      presets: List<ConversionPreset>.unmodifiable(presets),
    );
  }
}

class PickedFile {
  const PickedFile({required this.uri, required this.name, required this.size});
  final String uri;
  final String name;
  final int size;

  factory PickedFile.fromJson(Map<String, dynamic> json) => PickedFile(
        uri: (json['uri'] ?? '').toString(),
        name: (json['name'] ?? 'file').toString(),
        size: _intValue(json['size']),
      );
}

class SaveResult {
  const SaveResult({required this.uri, required this.name});
  final String uri;
  final String name;

  factory SaveResult.fromJson(Map<String, dynamic> json) => SaveResult(
        uri: (json['uri'] ?? '').toString(),
        name: (json['name'] ?? '').toString(),
      );
}

/// Decision returned by the Rust update evaluator for a GitHub Releases feed.
class UpdateInfo {
  const UpdateInfo({
    required this.status,
    required this.currentVersion,
    this.latestVersion,
    this.latestTag,
    required this.updateAvailable,
    required this.releaseNotes,
    this.releaseUrl,
    this.downloadUrl,
    this.downloadName,
    this.checksumUrl,
    this.apkSize,
    this.publishedAt,
    required this.message,
  });

  final String status;
  final String currentVersion;
  final String? latestVersion;
  final String? latestTag;
  final bool updateAvailable;
  final String releaseNotes;
  final String? releaseUrl;
  final String? downloadUrl;
  final String? downloadName;
  final String? checksumUrl;
  final int? apkSize;
  final String? publishedAt;
  final String message;

  factory UpdateInfo.fromJson(Map<String, dynamic> json) => UpdateInfo(
        status: (json['status'] ?? 'up_to_date').toString(),
        currentVersion: (json['currentVersion'] ?? '').toString(),
        latestVersion: json['latestVersion']?.toString(),
        latestTag: json['latestTag']?.toString(),
        updateAvailable: json['updateAvailable'] == true,
        releaseNotes: (json['releaseNotes'] ?? '').toString(),
        releaseUrl: json['releaseUrl']?.toString(),
        downloadUrl: json['downloadUrl']?.toString(),
        downloadName: json['downloadName']?.toString(),
        checksumUrl: json['checksumUrl']?.toString(),
        apkSize: json['apkSize'] == null ? null : _intValue(json['apkSize']),
        publishedAt: json['publishedAt']?.toString(),
        message: (json['message'] ?? '').toString(),
      );
}

class InspectedFile {
  const InspectedFile({
    required this.picked,
    required this.stagedPath,
    required this.detected,
  });

  final PickedFile picked;
  final String stagedPath;
  final DetectedFile detected;
}

class CategoryInfo {
  const CategoryInfo({
    required this.key,
    required this.title,
    required this.tagline,
    required this.blurb,
    required this.pickerMimes,
  });

  final String key;
  final String title;
  final String tagline;
  final String blurb;
  final List<String> pickerMimes;
}

/// Static format metadata mirrored from the Rust format registry for labels and SAF MIME types.
/// The Rust planner remains the single source of truth for which conversions are offered.
class FormatCatalog {
  static const List<CategoryInfo> categories = [
    CategoryInfo(
      key: 'image',
      title: 'Images',
      tagline: 'Photos & graphics',
      blurb: 'JPG · PNG · WebP · BMP · GIF · TIFF · ICO → PDF · HEIC input',
      pickerMimes: ['image/*'],
    ),
    CategoryInfo(
      key: 'document',
      title: 'Documents',
      tagline: 'Docs & sheets',
      blurb: 'TXT · Markdown · HTML · CSV · XLSX → HTML, PDF, XLSX, CSV',
      pickerMimes: [
        'text/*',
        'application/pdf',
        'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'application/vnd.ms-excel',
      ],
    ),
    CategoryInfo(
      key: 'audio',
      title: 'Audio',
      tagline: 'Music & voice',
      blurb: 'MP3 · WAV · FLAC · AAC · M4A · OGG · OPUS · WMA · AIFF · ALAC',
      pickerMimes: ['audio/*'],
    ),
    CategoryInfo(
      key: 'video',
      title: 'Video',
      tagline: 'Clips & soundtracks',
      blurb: 'MP4 · WebM · MKV or extract the soundtrack as audio',
      pickerMimes: ['video/*'],
    ),
    CategoryInfo(
      key: 'archive',
      title: 'Archives',
      tagline: 'Zips & bundles',
      blurb: 'ZIP · 7Z · TAR · GZ · TGZ → ZIP, TAR, TAR.GZ or extract',
      pickerMimes: [
        'application/zip',
        'application/x-zip-compressed',
        'application/x-7z-compressed',
        'application/x-tar',
        'application/gzip',
        'application/x-gzip',
      ],
    ),
  ];

  static const Map<String, String> _labels = {
    'jpg': 'JPG', 'png': 'PNG', 'webp': 'WebP', 'bmp': 'BMP', 'gif': 'GIF',
    'tiff': 'TIFF', 'ico': 'ICO', 'heic': 'HEIC / HEIF', 'avif': 'AVIF',
    'pdf': 'PDF', 'docx': 'DOCX', 'doc': 'DOC', 'txt': 'TXT', 'rtf': 'RTF',
    'odt': 'ODT', 'html': 'HTML', 'epub': 'EPUB', 'md': 'Markdown',
    'xlsx': 'XLSX', 'xls': 'XLS', 'csv': 'CSV', 'tsv': 'TSV', 'pptx': 'PPTX',
    'ppt': 'PPT', 'mp3': 'MP3', 'wav': 'WAV', 'flac': 'FLAC', 'aac': 'AAC',
    'm4a': 'M4A', 'ogg': 'OGG', 'opus': 'OPUS', 'wma': 'WMA', 'aiff': 'AIFF',
    'alac': 'ALAC', 'mp4': 'MP4', 'mkv': 'MKV', 'mov': 'MOV', 'avi': 'AVI',
    'webm': 'WebM', 'wmv': 'WMV', 'flv': 'FLV', '3gp': '3GP', 'zip': 'ZIP',
    '7z': '7Z', 'tar': 'TAR', 'gz': 'GZ', 'tgz': 'TGZ', 'extract': 'Extract files',
    'unknown': 'Unknown',
  };

  static String label(String id) => _labels[id] ?? id.toUpperCase();

  static String mime(String id) {
    switch (id) {
      case 'jpg':
        return 'image/jpeg';
      case 'png':
        return 'image/png';
      case 'webp':
        return 'image/webp';
      case 'bmp':
        return 'image/bmp';
      case 'gif':
        return 'image/gif';
      case 'tiff':
        return 'image/tiff';
      case 'ico':
        return 'image/x-icon';
      case 'heic':
        return 'image/heic';
      case 'pdf':
        return 'application/pdf';
      case 'txt':
        return 'text/plain';
      case 'html':
        return 'text/html';
      case 'md':
        return 'text/markdown';
      case 'xlsx':
        return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'xls':
        return 'application/vnd.ms-excel';
      case 'csv':
        return 'text/csv';
      case 'mp3':
        return 'audio/mpeg';
      case 'wav':
        return 'audio/wav';
      case 'flac':
        return 'audio/flac';
      case 'aac':
        return 'audio/aac';
      case 'm4a':
      case 'alac':
        return 'audio/mp4';
      case 'ogg':
        return 'audio/ogg';
      case 'opus':
        return 'audio/opus';
      case 'wma':
        return 'audio/x-ms-wma';
      case 'aiff':
        return 'audio/aiff';
      case 'mp4':
        return 'video/mp4';
      case 'mkv':
        return 'video/x-matroska';
      case 'mov':
        return 'video/quicktime';
      case 'avi':
        return 'video/x-msvideo';
      case 'webm':
        return 'video/webm';
      case 'wmv':
        return 'video/x-ms-wmv';
      case 'flv':
        return 'video/x-flv';
      case '3gp':
        return 'video/3gpp';
      case 'zip':
        return 'application/zip';
      case '7z':
        return 'application/x-7z-compressed';
      case 'tar':
        return 'application/x-tar';
      case 'gz':
      case 'tgz':
        return 'application/gzip';
      default:
        return 'application/octet-stream';
    }
  }

  /// Formats that can be pinned for one-tap conversion from Home.
  static const List<String> favoriteFormats = ['jpg', 'png', 'webp', 'pdf', 'mp3', 'mp4', 'zip'];
  static const int maxFavoriteFormats = 6;

  static String categoryForFormat(String format) {
    switch (format) {
      case 'jpg':
      case 'png':
      case 'webp':
      case 'bmp':
      case 'gif':
      case 'tiff':
      case 'ico':
      case 'heic':
      case 'avif':
        return 'image';
      case 'pdf':
      case 'md':
      case 'txt':
      case 'html':
      case 'docx':
      case 'xlsx':
      case 'xls':
      case 'csv':
      case 'tsv':
        return 'document';
      case 'mp3':
      case 'wav':
      case 'flac':
      case 'aac':
      case 'm4a':
      case 'ogg':
      case 'opus':
      case 'wma':
      case 'aiff':
      case 'alac':
        return 'audio';
      case 'mp4':
      case 'mkv':
      case 'mov':
      case 'avi':
      case 'webm':
      case 'wmv':
      case 'flv':
      case '3gp':
        return 'video';
      case 'zip':
      case '7z':
      case 'tar':
      case 'gz':
      case 'tgz':
        return 'archive';
      default:
        return 'unsupported';
    }
  }

  static List<String> pickerMimesForFormat(String format) {
    final category = categoryForFormat(format);
    for (final info in categories) {
      if (info.key == category) return info.pickerMimes;
    }
    return const ['*/*'];
  }

  /// Exact size change from a finished conversion, e.g. "48% smaller".
  static String? sizeChangeLabel(int inputBytes, int outputBytes) {
    if (inputBytes <= 0 || outputBytes <= 0) return null;
    final delta = ((outputBytes - inputBytes) * 100 / inputBytes).round();
    if (delta == 0) return 'same size';
    if (delta < 0) return '${-delta}% smaller';
    return '$delta% larger';
  }

  static String categoryLabel(String key) =>
      categories.where((c) => c.key == key).map((c) => c.title).firstOrNull ?? 'Files';

  // Output names, base names and cache filename sanitisation are derived by Rust
  // (`RustCore.suggestedOutputNameSync` / `sanitizeFileNameSync` / `baseNameSync`).

  // Option helpers shared by the convert and batch screens.
  static const List<String> imageResizeFormats = ['jpg', 'png', 'webp', 'bmp', 'tiff', 'pdf'];
  static const List<int> imageEdgeSteps = [2048, 1280, 800];
  static const List<String> audioBitrateFormats = ['mp3', 'm4a', 'opus'];
  static const List<int> audioBitrateSteps = [96, 128, 192, 256, 320];
  static const List<String> videoResizeFormats = ['mp4', 'webm', 'mkv'];
  static const List<int> videoShortEdgeSteps = [1080, 720, 480];

  static String formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024.0;
    var index = 0;
    while (value >= 1024.0 && index < units.length - 1) {
      value /= 1024.0;
      index++;
    }
    return value >= 100
        ? '${value.toStringAsFixed(0)} ${units[index]}'
        : '${value.toStringAsFixed(1)} ${units[index]}';
  }

  static String formatDate(int epochMs) {
    final d = DateTime.fromMillisecondsSinceEpoch(epochMs);
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }
}

/// User-facing processing location. Internal execution details stay out of the UI.
String engineLabel(String? engine) {
  switch (engine) {
    case null:
    case '':
      return 'Pending';
    case 'online-rust':
      return 'Online';
    default:
      return 'On device';
  }
}

String statusLabel(String status) {
  switch (status) {
    case JobStatus.queued:
      return 'Queued';
    case JobStatus.running:
      return 'Converting';
    case JobStatus.done:
      return 'Done';
    case JobStatus.failed:
      return 'Failed';
    case JobStatus.cancelled:
      return 'Cancelled';
    default:
      return status;
  }
}


/// Short, friendly recovery guidance for failed jobs. The original engine message stays visible too.
class ErrorExplanation {
  const ErrorExplanation(this.title, this.hint);
  final String title;
  final String hint;
}

ErrorExplanation explainJobError(String? code, String? message) {
  final upper = (code ?? '').toUpperCase();
  final lower = (message ?? '').toLowerCase();
  if (upper.contains('UNSUPPORTED') || upper == 'WRONG_ENGINE') {
    return const ErrorExplanation('Conversion not supported', 'Pick a different output format, or remove this item.');
  }
  if (upper.startsWith('INPUT_') || lower.contains('could not read') || lower.contains('could not be read')) {
    return const ErrorExplanation('File could not be read', 'Pick the file again from its original location, then retry.');
  }
  if (upper.startsWith('ARCHIVE') || upper.contains('PASSWORD') || lower.contains('password') || lower.contains('encrypted')) {
    return const ErrorExplanation('Archive problem', 'Check the archive password, or convert this file on its own.');
  }
  if (upper == 'CANCELLED' || lower.contains('cancelled')) {
    return const ErrorExplanation('Cancelled', 'Nothing was saved. Retry when you are ready.');
  }
  if (upper.startsWith('ONLINE_') || upper.startsWith('NETWORK') || lower.contains('timed out') || lower.contains('connection')) {
    return const ErrorExplanation('Online conversion failed', 'Check your connection and the endpoint in Settings, then retry.');
  }
  if (upper == 'VALIDATION_FAILED' || lower.contains('verified')) {
    return const ErrorExplanation('Output could not be verified', 'Try a different target format or adjust the quality options.');
  }
  if (upper == 'IO_ERROR' || lower.contains('no space') || upper.contains('STORAGE')) {
    return const ErrorExplanation('Storage problem', 'Free up some space on this phone, then retry.');
  }
  if (upper == 'MEDIA_ERROR' || upper == 'PLATFORM_ERROR' || upper == 'PLATFORM_ENGINE_FAILED' || upper == 'ENGINE_UNAVAILABLE') {
    return const ErrorExplanation('Converter hit a snag', 'Retry once; if it still fails, try a different target format.');
  }
  return const ErrorExplanation('Conversion failed', 'Retry the conversion, or pick a different output format.');
}
