import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/online_client.dart';
import '../core/rust_core.dart';
import '../models.dart';
import '../platform/feedback.dart';
import '../platform/platform_bridge.dart';

typedef OnlineClientBuilder = OnlineClient Function(Uri endpoint, String token);

class OnlineConfigException implements Exception {
  const OnlineConfigException(this.message);
  final String message;
  @override
  String toString() => message;
}

class OnlineConsentException implements Exception {
  const OnlineConsentException(this.message);
  final String message;
  @override
  String toString() => message;
}

class JobActionResult {
  const JobActionResult({required this.ok, required this.message, this.cancelled = false});
  final bool ok;
  final String message;
  final bool cancelled;
}

class _JobFailure implements Exception {
  const _JobFailure(this.code, this.message);
  final String code;
  final String message;
}

class _OutputRef {
  const _OutputRef({this.path, required this.name, required this.format, required this.extract});
  final String? path;
  final String name;
  final String format;
  final bool extract;
}

/// Owns queue, history, persisted settings and the sequential job runner.
///
/// All format decisions and pure-Rust conversions go straight to Rust through [RustCore].
/// Platform-engine jobs (FFmpegKit / WebView print / HEIC decoder) are delegated to the
/// Kotlin platform channel, which calls back into the same Rust library over JNI.
class AppController extends ChangeNotifier {
  AppController({
    RustCore? core,
    PlatformBridge? platform,
    OnlineClientBuilder? onlineClientBuilder,
    this.allowInsecureLoopback = false,
  })  : core = core ?? RustCore(),
        platform = platform ?? PlatformBridge(),
        _onlineClientBuilder = onlineClientBuilder ??
            ((endpoint, token) => OnlineClient(
                  endpoint: endpoint,
                  token: token,
                  allowInsecureLoopback: allowInsecureLoopback,
                )) {
    feedbackService = FeedbackService(this.platform);
  }

  late final FeedbackService feedbackService;
  final RustCore core;
  final PlatformBridge platform;
  final OnlineClientBuilder _onlineClientBuilder;
  final bool allowInsecureLoopback;

  String filesDir = '';
  String cacheDir = '';
  AppSettings settings = const AppSettings();
  PlatformInfo? deviceInfo;
  String coreVersion = '';
  String coreUnavailableReason = '';
  List<ConvertJob> queue = [];
  List<HistoryRecord> history = [];
  bool initialized = false;
  String? activeJobId;
  bool queuePaused = false;

  bool _pumping = false;
  bool _disposed = false;
  final Map<String, String> _secrets = {};
  final Set<String> _cancelRequested = {};
  final Map<String, CancellationSignal> _onlineSignals = {};
  Timer? _progressTimer;
  bool _progressNotifyPending = false;

  /// Bumped whenever queue/history state is persisted. Screens select on these integers so a
  /// progress tick never has to re-serialize the whole list to decide whether to rebuild.
  int queueRevision = 0;
  int historyRevision = 0;

  bool get isBusy => activeJobId != null;
  int get activeCount => queue.where((j) => JobStatus.isActive(j.status)).length;
  int get queuedCount => queue.where((j) => j.status == JobStatus.queued).length;
  String get _henkaFiles => '$filesDir/henka';
  String get _henkaCache => '$cacheDir/henka';

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// Coalesces rapid progress updates (Rust polling ticks, upload callbacks) into at most one
  /// notification every 80 ms. Completion, failure, cancellation and queue changes always call
  /// [_notify] immediately, so screens never lag behind terminal states.
  void _notifyProgress() {
    if (_disposed || _progressNotifyPending) return;
    _progressNotifyPending = true;
    _progressTimer = Timer(const Duration(milliseconds: 80), () {
      _progressNotifyPending = false;
      _notify();
    });
  }

  /// Drops a pending throttled progress tick because a synchronous state change is about to
  /// notify listeners itself.
  void _cancelProgressTick() {
    _progressTimer?.cancel();
    _progressTimer = null;
    _progressNotifyPending = false;
  }

  /// Play a subtle UI or conversion cue, respecting the saved sound/haptics preferences.
  void feedback(String kind) {
    feedbackService
      ..soundEnabled = settings.soundEnabled
      ..hapticsEnabled = settings.hapticsEnabled;
    unawaited(feedbackService.trigger(kind));
  }

  // ---------------------------------------------------------------------------
  // Startup and persistence
  // ---------------------------------------------------------------------------

  Future<void> init() async {
    try {
      final paths = await platform.getPaths();
      filesDir = paths.filesDir;
      cacheDir = paths.cacheDir;
    } catch (_) {
      filesDir = '';
      cacheDir = '';
    }
    try {
      deviceInfo = await platform.getDeviceInfo();
    } catch (_) {
      deviceInfo = null;
    }
    try {
      final version = core.versionSync();
      coreVersion = (version['core'] ?? version['version'] ?? '').toString();
    } catch (e) {
      coreUnavailableReason = e.toString();
      coreVersion = '';
    }

    final hadQueueFile = _henkaFiles.isNotEmpty && File('$_henkaFiles/queue.json').existsSync();
    final hadHistoryFile = _henkaFiles.isNotEmpty && File('$_henkaFiles/history.json').existsSync();
    final loadedSettings = AppSettings.fromJson(_readJsonSync('settings'));
    settings = (loadedSettings.onlineEnabled && validateOnlineSettings(loadedSettings) != null)
        ? loadedSettings.copyWith(onlineEnabled: false)
        : loadedSettings;
    feedbackService
      ..soundEnabled = settings.soundEnabled
      ..hapticsEnabled = settings.hapticsEnabled;
    queuePaused = false;

    history = _loadHistory();
    queue = _loadQueue();
    var queueChanged = false;
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final job in queue) {
      if (job.status == JobStatus.running) {
        queueChanged = true;
        if (job.online) {
          job
            ..status = JobStatus.failed
            ..stage = 'Failed'
            ..errorCode = 'INTERRUPTED'
            ..errorMessage = 'The online upload was interrupted when the app closed. Retry to confirm and upload again.'
            ..finishedAt = now;
          _addHistory(job);
        } else {
          job
            ..status = JobStatus.queued
            ..progress = 0
            ..stage = 'Queued';
        }
      }
    }
    // Drop stale staged paths that no longer exist (cache may have been cleared by Android).
    for (final job in queue) {
      final path = job.stagedInputPath;
      if (path != null && path.isNotEmpty && !File(path).existsSync()) {
        job.stagedInputPath = null;
        queueChanged = true;
      }
    }
    if (_henkaFiles.isNotEmpty) {
      try {
        final dir = Directory(_henkaFiles);
        if (!dir.existsSync()) dir.createSync(recursive: true);
      } catch (_) {}
    }
    initialized = true;
    // First launch creates both files. Later launches only rewrite queue.json when recovery
    // actually repaired something, avoiding two full JSON encodes/writes on every cold start.
    if (queueChanged || !hadQueueFile) {
      _persistQueue();
    } else {
      queueRevision++;
    }
    if (!hadHistoryFile) {
      _persistHistory();
    } else {
      historyRevision++;
    }
    _notify();
    unawaited(_pumpQueue());
  }

  Map<String, dynamic>? _readJsonSync(String name) {
    if (_henkaFiles.isEmpty) return null;
    try {
      final file = File('$_henkaFiles/$name.json');
      if (!file.existsSync()) return null;
      final decoded = jsonDecode(file.readAsStringSync());
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return null;
  }

  void _writeJsonSync(String name, Object value) {
    if (_henkaFiles.isEmpty) return;
    try {
      final dir = Directory(_henkaFiles);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      final file = File('${dir.path}/$name.json');
      final tmp = File('${file.path}.tmp');
      tmp.writeAsStringSync(jsonEncode(value), flush: true);
      // rename(2) replaces an existing target atomically on Android/Linux, so there is no
      // window where the persisted file is missing and one fewer syscall per save.
      tmp.renameSync(file.path);
    } catch (_) {
      // Persistence is best-effort; a full disk must not crash an active conversion.
    }
  }

  List<ConvertJob> _loadQueue() {
    final raw = _readJsonSync('queue');
    final list = raw?['jobs'];
    if (list is! List) return [];
    final out = <ConvertJob>[];
    for (final item in list) {
      if (item is Map) {
        try {
          out.add(ConvertJob.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {}
      }
    }
    return out;
  }

  List<HistoryRecord> _loadHistory() {
    final raw = _readJsonSync('history');
    final list = raw?['records'];
    if (list is! List) return [];
    final out = <HistoryRecord>[];
    for (final item in list) {
      if (item is Map) {
        try {
          out.add(HistoryRecord.fromJson(Map<String, dynamic>.from(item)));
        } catch (_) {}
      }
    }
    return out;
  }

  void _persistQueue() {
    queueRevision++;
    _writeJsonSync('queue', {'jobs': queue.map((j) => j.toJson()).toList()});
  }

  void _persistHistory() {
    historyRevision++;
    _writeJsonSync('history', {'records': history.map((h) => h.toJson()).toList()});
  }

  void _persistSettings() => _writeJsonSync('settings', settings.toJson());

  void _addHistory(ConvertJob job) {
    history.removeWhere((h) => h.id == job.id);
    history.insert(0, HistoryRecord.fromJob(job));
    while (history.length > 200) {
      final dropped = history.removeLast();
      _deleteLocalPath(dropped.outputPath);
    }
  }

  // ---------------------------------------------------------------------------
  // Settings and online endpoint validation
  // ---------------------------------------------------------------------------

  String? validateOnlineSettings(AppSettings candidate) {
    if (!candidate.onlineEnabled) return null;
    return onlineEndpointError(candidate.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback);
  }

  Future<void> updateSettings(AppSettings next) async {
    final problem = validateOnlineSettings(next);
    if (problem != null) throw OnlineConfigException(problem);
    settings = next;
    feedbackService
      ..soundEnabled = settings.soundEnabled
      ..hapticsEnabled = settings.hapticsEnabled;
    _persistSettings();
    _notify();
  }

  bool isFavoriteFormat(String format) => settings.favoriteFormats.contains(format);

  Future<void> toggleFavoriteFormat(String format) async {
    if (!FormatCatalog.favoriteFormats.contains(format)) return;
    final next = List<String>.from(settings.favoriteFormats);
    if (next.contains(format)) {
      next.remove(format);
    } else {
      if (next.length >= FormatCatalog.maxFavoriteFormats) next.removeAt(0);
      next.add(format);
    }
    await updateSettings(settings.copyWith(favoriteFormats: List<String>.unmodifiable(next)));
  }

  List<ConversionPreset> presetsFor(String targetFormat) =>
      settings.presets.where((p) => p.targetFormat == targetFormat).toList(growable: false);

  /// Save the current conversion options as a named preset for [targetFormat]. Saving with an
  /// existing name replaces that preset so a preset list stays short and predictable.
  Future<ConversionPreset> savePreset({
    required String name,
    required String targetFormat,
    required ConvertSettings options,
  }) async {
    final clean = name.trim();
    if (clean.isEmpty) throw const FormatException('Give this preset a name.');
    if (clean.length > 32) throw const FormatException('Keep preset names to 32 characters or fewer.');
    if (!ConversionPreset.allowedFormats.contains(targetFormat)) {
      throw const FormatException('This target cannot be saved as a preset.');
    }
    final maxEdge = (options.maxWidth != null && options.maxWidth == options.maxHeight)
        ? options.maxWidth
        : (options.maxWidth ?? options.maxHeight);
    final preset = ConversionPreset(
      id: settings.presets
              .where((p) => p.name.toLowerCase() == clean.toLowerCase() && p.targetFormat == targetFormat)
              .map((p) => p.id)
              .firstOrNull ??
          newId('preset'),
      name: clean,
      targetFormat: targetFormat,
      quality: options.quality,
      lossless: options.lossless,
      maxEdge: maxEdge,
      bitrateKbps: options.bitrateKbps,
      width: options.width,
      height: options.height,
      pageSize: options.pageSize,
      orientation: options.orientation,
    );
    final next = List<ConversionPreset>.from(settings.presets);
    final existing = next.indexWhere((p) => p.id == preset.id);
    if (existing >= 0) {
      next[existing] = preset;
    } else {
      if (next.length >= AppSettings.maxPresets) {
        throw const FormatException('You can keep up to 20 presets. Delete one before adding another.');
      }
      next.add(preset);
    }
    await updateSettings(settings.copyWith(presets: List<ConversionPreset>.unmodifiable(next)));
    return preset;
  }

  Future<void> deletePreset(String id) async {
    if (!settings.presets.any((p) => p.id == id)) return;
    final next = settings.presets.where((p) => p.id != id).toList();
    await updateSettings(settings.copyWith(presets: List<ConversionPreset>.unmodifiable(next)));
  }

  /// Stops the queue from picking up the next job. An in-flight job is allowed to finish.
  void pauseQueue() {
    if (queuePaused) return;
    queuePaused = true;
    _notify();
  }

  void resumeQueue() {
    if (!queuePaused) return;
    queuePaused = false;
    _notify();
    unawaited(_pumpQueue());
  }

  // ---------------------------------------------------------------------------
  // Detection, planning and inspection
  // ---------------------------------------------------------------------------

  List<PlanTarget> targetsFor(DetectedFile detected, {bool lossless = false}) {
    final targets = core.targetsForSync(
      inputFormat: detected.format,
      animated: detected.animated,
      lossless: lossless,
      pages: detected.pages,
    );
    if (detected.category == 'archive' && detected.supported && !targets.any((t) => t.outputFormat == 'extract')) {
      return [
        ...targets,
        const PlanTarget(
          outputFormat: 'extract',
          outputLabel: 'Extract files',
          outputExtension: '',
          engine: 'rust',
          reason: 'Extract entries safely into a new folder.',
          limitations: [],
        ),
      ];
    }
    return targets;
  }

  PlanResult planFor(DetectedFile detected, PlanTarget target, ConvertSettings settings) {
    final operation = target.outputFormat == 'extract' ? 'extract' : null;
    return PlanResult.fromJson(core.planSync(
      inputFormat: detected.format,
      outputFormat: target.outputFormat,
      animated: detected.animated,
      lossless: settings.lossless ?? false,
      pages: detected.pages,
      operation: operation,
    ));
  }

  Future<InspectedFile> inspectPicked(PickedFile picked) async {
    final map = await platform.stageInput(uri: picked.uri, name: picked.name);
    final stagedPath = (map['path'] ?? '').toString();
    if (stagedPath.isEmpty) {
      throw const CoreException('INPUT_READ_FAILED', 'Could not read the selected file into Henka\'s private cache.');
    }
    try {
      final detected = await core.detectAsync(path: stagedPath, displayName: picked.name);
      return InspectedFile(picked: picked, stagedPath: stagedPath, detected: detected);
    } catch (e) {
      _deleteLocalPath(stagedPath);
      rethrow;
    }
  }

  Future<void> discardStaged(InspectedFile inspected) async {
    if (inspected.stagedPath.startsWith('$_henkaCache/')) {
      _deleteLocalPath(inspected.stagedPath);
    } else {
      await platform.deletePath(inspected.stagedPath);
    }
  }

  bool targetSupportsOnline(DetectedFile detected, PlanTarget target, ConvertSettings settings) {
    if (target.outputFormat == 'extract') return false;
    if (settings.password != null && settings.password!.isNotEmpty) return false;
    try {
      final plan = planFor(detected, target, settings);
      return plan.supported && plan.engine == 'rust';
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Queue operations
  // ---------------------------------------------------------------------------

  Future<void> enqueueJobs(List<ConvertJob> jobs, {bool onlineConsentGiven = false}) async {
    if (jobs.isEmpty) return;
    final onlineJobs = jobs.where((j) => j.online).toList();
    if (onlineJobs.isNotEmpty) {
      if (!onlineConsentGiven) {
        throw const OnlineConsentException('Online upload consent is required before a file leaves this device.');
      }
      if (!settings.onlineEnabled) {
        throw const OnlineConsentException('Online processing is turned off in Settings.');
      }
      final endpoint = parseOnlineEndpoint(settings.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback);
      if (endpoint == null) {
        throw OnlineConsentException(onlineEndpointError(settings.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback) ?? 'Online endpoint is not configured.');
      }
      for (final job in onlineJobs) {
        if (job.isExtract) {
          throw const OnlineConsentException('Archive extraction is only available on-device.');
        }
        if (job.settings.password != null && job.settings.password!.isNotEmpty) {
          throw const OnlineConsentException('Encrypted archives must be converted on-device.');
        }
        final plan = core.planSync(
          inputFormat: job.inputFormat,
          outputFormat: job.outputFormat,
          animated: job.animated,
          lossless: job.settings.lossless ?? false,
          pages: job.pages,
        );
        if (!plan['supported']! || (plan['engine'] ?? 'none') != 'rust') {
          throw const OnlineConsentException('This target is only available online for simpler conversions. Use on-device conversion for this format.');
        }
      }
    }
    for (final job in jobs) {
      final password = job.settings.password;
      if (password != null && password.isNotEmpty) _secrets[job.id] = password;
      queue.add(job);
    }
    _persistQueue();
    _notify();
    unawaited(_pumpQueue());
  }

  ConvertJob? jobById(String id) {
    for (final job in queue) {
      if (job.id == id) return job;
    }
    return null;
  }

  Future<void> _pumpQueue() async {
    if (_pumping) return;
    _pumping = true;
    try {
      while (!_disposed) {
        if (queuePaused) break;
        ConvertJob? next;
        for (final job in queue) {
          if (job.status == JobStatus.queued) {
            next = job;
            break;
          }
        }
        if (next == null) break;
        await _runJob(next);
      }
    } finally {
      _pumping = false;
      activeJobId = null;
      _cancelProgressTick();
      _notify();
    }
  }

  void _setStage(ConvertJob job, int percent, String stage) {
    final clamped = percent.clamp(0, 99);
    final nextPercent = clamped > job.progress ? clamped : job.progress;
    if (job.progress == nextPercent && job.stage == stage) return;
    job.progress = nextPercent;
    job.stage = stage;
    _notifyProgress();
  }

  Future<void> _runJob(ConvertJob job) async {
    activeJobId = job.id;
    _cancelRequested.remove(job.id);
    job
      ..status = JobStatus.running
      ..progress = 1
      ..stage = 'Starting'
      ..warnings = []
      ..errorCode = null
      ..errorMessage = null
      ..validation = null
      ..outputBytes = 0
      ..outputPath = null
      ..engine = null
      ..finishedAt = null
      ..savedUri = null
      ..savedName = null;
    history.removeWhere((h) => h.id == job.id);
    _persistQueue();
    _notify();
    feedback('start');

    try {
      var inputPath = job.stagedInputPath;
      if (inputPath == null || inputPath.isEmpty || !File(inputPath).existsSync()) {
        _setStage(job, 2, 'Reading input');
        final staged = await platform.stageInput(uri: job.inputUri, name: job.inputName);
        inputPath = (staged['path'] ?? '').toString();
        if (inputPath.isEmpty) {
          throw const CoreException('INPUT_READ_FAILED', 'Could not read the selected input file. Pick it again.');
        }
        job.stagedInputPath = inputPath;
      }
      if (_cancelRequested.contains(job.id)) {
        await _finishJob(job, cancelled: true);
        return;
      }
      if (job.online) {
        await _runOnline(job, inputPath);
      } else {
        await _runOnDevice(job, inputPath);
      }
    } on CoreException catch (e) {
      await _finishJob(job, failureCode: e.code, failureMessage: e.message);
    } on OnlineException catch (e) {
      await _finishJob(job, failureCode: e.code, failureMessage: e.message);
    } on _JobFailure catch (e) {
      await _finishJob(job, failureCode: e.code, failureMessage: e.message);
    } on PlatformException catch (e) {
      final code = (e.code.isEmpty) ? 'PLATFORM_ERROR' : e.code;
      await _finishJob(job, failureCode: code, failureMessage: e.message ?? 'Android platform error (${e.code}).');
    } on FileSystemException catch (e) {
      await _finishJob(job, failureCode: 'IO_ERROR', failureMessage: 'File error: ${e.message}');
    } catch (e) {
      await _finishJob(job, failureCode: _cancelRequested.contains(job.id) ? 'CANCELLED' : 'UNEXPECTED_ERROR', failureMessage: _cancelRequested.contains(job.id) ? 'Conversion was cancelled.' : 'Unexpected error: $e');
    } finally {
      _cancelRequested.remove(job.id);
      _onlineSignals.remove(job.id);
      if (activeJobId == job.id) activeJobId = null;
      _cancelProgressTick();
      _notify();
    }
  }

  String _outputDirFor(ConvertJob job) {
    final dir = Directory('$_henkaCache/outputs/${job.id}');
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    return dir.path;
  }

  Map<String, dynamic> _convertRequest(ConvertJob job, String inputPath, String outputPath) {
    final password = _secrets[job.id];
    final engineSettings = password != null && password.isNotEmpty ? job.settings.withPassword(password) : job.settings;
    return {
      'jobId': job.id,
      'inputPath': inputPath,
      'outputPath': outputPath,
      'inputFormat': job.inputFormat,
      'outputFormat': job.outputFormat,
      'settings': engineSettings.toJson(includePassword: true),
      'displayName': job.inputName,
      if (job.isExtract) 'operation': 'extract',
      'animated': job.animated,
      'pages': job.pages,
    };
  }

  Future<void> _runOnDevice(ConvertJob job, String inputPath) async {
    final plan = planFor(
      DetectedFile(
        format: job.inputFormat,
        label: job.inputLabel,
        category: job.category,
        mime: FormatCatalog.mime(job.inputFormat),
        confidence: 'high',
        sizeBytes: 0,
        supported: true,
        animated: job.animated,
        pages: job.pages,
        warnings: const [],
        limitations: const [],
      ),
      PlanTarget(
        outputFormat: job.outputFormat,
        outputLabel: job.outputLabel,
        outputExtension: job.outputExtension,
        engine: 'none',
        reason: '',
        limitations: const [],
      ),
      job.settings,
    );
    if (!plan.supported) {
      throw CoreException('UNSUPPORTED_CONVERSION', plan.reason.isEmpty ? 'This conversion is not supported.' : plan.reason);
    }
    final engine = plan.engine;
    job.engine = engine;
    final outputDir = _outputDirFor(job);
    final String outputPath;
    if (job.isExtract) {
      outputPath = '$outputDir/extracted';
    } else {
      final fallbackExt = plan.outputExtension.isNotEmpty ? plan.outputExtension : job.outputFormat;
      outputPath = '$outputDir/${FormatCatalog.sanitizeFileName(job.outputName, fallback: 'output.$fallbackExt')}';
    }
    final request = _convertRequest(job, inputPath, outputPath);
    _setStage(job, 4, 'Starting');

    if (engine == 'rust') {
      await _runRustEngine(job, request, outputPath, plan);
    } else if (engine == 'webview' || engine == 'media' || engine == 'platform') {
      await _runPlatformEngine(job, request, outputPath, plan);
    } else {
      throw CoreException('WRONG_ENGINE', 'No execution engine is available for this conversion.');
    }
  }

  Future<void> _runRustEngine(ConvertJob job, Map<String, dynamic> request, String outputPath, PlanResult plan) async {
    ConvertOutcome? outcome;
    Object? caught;
    StackTrace? caughtStack;
    var completed = false;
    final future = core.convertAsync(request).then<void>((value) {
      outcome = value;
      completed = true;
    }).catchError((Object error, StackTrace stack) {
      caught = error;
      caughtStack = stack;
      completed = true;
    });
    while (!completed) {
      final snap = core.progressSync(job.id);
      if (snap.cancelled || _cancelRequested.contains(job.id)) {
        core.cancelSync(job.id);
      }
      if (snap.active && snap.percent > 0) {
        _setStage(job, snap.percent, snap.stage.isEmpty ? 'Converting' : snap.stage);
      } else if (_cancelRequested.contains(job.id)) {
        _setStage(job, job.progress, 'Cancelling…');
      }
      await Future<void>.delayed(const Duration(milliseconds: 110));
    }
    await future;
    if (caught != null) Error.throwWithStackTrace(caught!, caughtStack ?? StackTrace.current);
    final result = outcome!;
    if (_cancelRequested.contains(job.id) || result.error?.code == 'CANCELLED') {
      throw const _JobFailure('CANCELLED', 'Conversion was cancelled.');
    }
    if (!result.success) {
      final err = result.error;
      throw CoreException(err?.code ?? 'CONVERT_FAILED', err?.display ?? 'Conversion failed.');
    }
    final warnings = <String>[...job.warnings, ...result.warnings, ...plan.limitations];
    job.warnings = warnings.toSet().toList();

    if (job.isExtract) {
      final dir = Directory(outputPath);
      if (!dir.existsSync()) {
        throw const CoreException('VALIDATION_FAILED', 'The extraction finished without producing an output folder.');
      }
      final bytes = _directorySize(outputPath);
      job.outputBytes = bytes;
      job.validation = result.validation.isNotEmpty
          ? result.validation
          : 'Extracted ${FormatCatalog.formatBytes(bytes)} safely';
    } else {
      final file = File(outputPath);
      if (!file.existsSync() || file.lengthSync() <= 0) {
        throw const CoreException('VALIDATION_FAILED', 'The engine reported success but produced no output file.');
      }
      job.outputBytes = file.lengthSync();
      job.validation = result.validation.isNotEmpty
          ? result.validation
          : 'Output verified (${FormatCatalog.formatBytes(job.outputBytes)})';
    }
    job.outputPath = outputPath;
    await _finishJob(job, success: true);
  }

  Future<void> _runPlatformEngine(ConvertJob job, Map<String, dynamic> request, String outputPath, PlanResult plan) async {
    Map<String, dynamic>? result;
    Object? caught;
    StackTrace? caughtStack;
    var completed = false;
    final future = platform
        .runPlatformEngine({
          'jobId': job.id,
          'requestJson': jsonEncode(request),
          'outputPath': outputPath,
          'outputName': job.outputName,
        })
        .then<void>((value) {
          result = value;
          completed = true;
        })
        .catchError((Object error, StackTrace stack) {
          caught = error;
          caughtStack = stack;
          completed = true;
        });
    while (!completed) {
      if (_cancelRequested.contains(job.id)) {
        unawaited(platform.cancelPlatformJob(job.id));
      }
      try {
        final progress = await platform.platformProgress(job.id);
        final percent = (progress['percent'] as num?)?.toInt() ?? 0;
        final stage = (progress['stage'] ?? 'Working').toString();
        if (percent > 0) _setStage(job, percent, stage);
      } catch (_) {}
      await Future<void>.delayed(const Duration(milliseconds: 180));
    }
    await future;
    if (caught != null) Error.throwWithStackTrace(caught!, caughtStack ?? StackTrace.current);
    final map = result!;
    final success = map['success'] == true;
    final rawWarnings = map['warnings'];
    final warnings = rawWarnings is List ? rawWarnings.map((e) => e.toString()).where((e) => e.isNotEmpty) : const <String>[];
    if (!success) {
      final error = map['error'];
      var code = 'CONVERT_FAILED';
      var message = 'Conversion failed.';
      if (error is Map) {
        code = (error['code'] ?? code).toString();
        message = (error['message'] ?? message).toString();
      }
      if (warnings.isNotEmpty) {
        job.warnings = {...job.warnings, ...warnings}.toList();
      }
      throw _JobFailure(code, message);
    }
    if (_cancelRequested.contains(job.id)) {
      throw const _JobFailure('CANCELLED', 'Conversion was cancelled.');
    }
    if (job.isExtract) {
      throw const CoreException('WRONG_ENGINE', 'Platform engines cannot extract archives.');
    }
    final file = File(outputPath);
    if (!file.existsSync() || file.lengthSync() <= 0) {
      throw const CoreException('VALIDATION_FAILED', 'The conversion finished without producing an output file.');
    }
    job.outputPath = outputPath;
    job.outputBytes = file.lengthSync();
    job.engine = (map['engine'] ?? plan.engine).toString();
    final engineWarnings = map['warnings'];
    job.warnings = {
      ...job.warnings,
      ...warnings,
      ...(engineWarnings is List ? engineWarnings.map((e) => e.toString()) : const <String>[]),
      ...plan.limitations,
    }.where((e) => e.isNotEmpty).toList();
    final validation = (map['validation'] ?? '').toString();
    job.validation = validation.isNotEmpty ? validation : 'Output verified (${FormatCatalog.formatBytes(job.outputBytes)})';
    await _finishJob(job, success: true);
  }

  Future<void> _runOnline(ConvertJob job, String inputPath) async {
    if (!settings.onlineEnabled) {
      throw const CoreException('ONLINE_DISABLED', 'Online processing is turned off in Settings.');
    }
    final endpoint = parseOnlineEndpoint(settings.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback);
    if (endpoint == null) {
      throw OnlineException('ONLINE_BAD_ENDPOINT', onlineEndpointError(settings.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback) ?? 'Online endpoint is not configured.');
    }
    if (job.isExtract || job.outputFormat == 'extract') {
      throw const OnlineException('ONLINE_UNSUPPORTED', 'Archive extraction is only available on-device.');
    }
    final plan = planFor(
      DetectedFile(
        format: job.inputFormat,
        label: job.inputLabel,
        category: job.category,
        mime: FormatCatalog.mime(job.inputFormat),
        confidence: 'high',
        sizeBytes: 0,
        supported: true,
        animated: job.animated,
        pages: job.pages,
        warnings: const [],
        limitations: const [],
      ),
      PlanTarget(
        outputFormat: job.outputFormat,
        outputLabel: job.outputLabel,
        outputExtension: job.outputExtension,
        engine: 'none',
        reason: '',
        limitations: const [],
      ),
      job.settings.withPassword(null),
    );
    if (!plan.supported || plan.engine != 'rust') {
      throw OnlineException(
        'ONLINE_UNSUPPORTED',
        plan.supported
            ? 'This target is only available on-device.'
            : (plan.reason.isEmpty ? 'This conversion is not supported.' : plan.reason),
      );
    }
    final outputDir = _outputDirFor(job);
    final ext = plan.outputExtension.isNotEmpty ? plan.outputExtension : job.outputFormat;
    final outputPath = '$outputDir/${FormatCatalog.sanitizeFileName(job.outputName, fallback: 'output.$ext')}';
    final signal = CancellationSignal();
    _onlineSignals[job.id] = signal;
    if (_cancelRequested.contains(job.id)) signal.cancel();
    final client = _onlineClientBuilder(endpoint, settings.onlineToken);
    _setStage(job, 3, 'Connecting');
    OnlineResult? converted;
    try {
      converted = await client.convert(
        jobId: job.id,
        inputPath: inputPath,
        displayName: job.inputName,
        outputFormat: job.outputFormat,
        settings: job.settings.withPassword(null),
        animated: job.animated,
        pages: job.pages,
        signal: signal,
        onStage: (stage, percent) {
          if (!_disposed) _setStage(job, percent, stage);
        },
      );
    } finally {
      _onlineSignals.remove(job.id);
    }
    if (_cancelRequested.contains(job.id)) {
      throw const _JobFailure('CANCELLED', 'Conversion was cancelled.');
    }
    final result = converted;
    final file = File(outputPath);
    if (file.existsSync()) file.deleteSync();
    file.writeAsBytesSync(result.bytes, flush: true);
    _setStage(job, 94, 'Verifying output');
    final validation = await core.validateAsync(
      path: outputPath,
      expectedFormat: job.outputFormat,
      displayName: job.outputName,
    );
    if (_cancelRequested.contains(job.id)) {
      _deleteLocalPath(outputDir);
      throw const _JobFailure('CANCELLED', 'Conversion was cancelled.');
    }
    job.outputPath = outputPath;
    job.outputBytes = file.lengthSync();
    job.engine = result.engine;
    job.validation = (validation['validation'] ?? '').toString().isNotEmpty
        ? validation['validation'].toString()
        : (result.validation.isNotEmpty ? result.validation : 'Output verified (${FormatCatalog.formatBytes(job.outputBytes)})');
    job.warnings = {...result.warnings, ...plan.limitations}.where((e) => e.isNotEmpty).toList();
    await _finishJob(job, success: true);
  }

  Future<void> _finishJob(ConvertJob job, {bool success = false, bool cancelled = false, String? failureCode, String? failureMessage}) async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final wasCancelled = cancelled || failureCode == 'CANCELLED' || _cancelRequested.contains(job.id);
    if (success) {
      job
        ..status = JobStatus.done
        ..progress = 100
        ..stage = 'Done'
        ..errorCode = null
        ..errorMessage = null
        ..finishedAt = now;
      if (job.online) {
        // The remote copy is gone as soon as the response completed; keep nothing secret in memory.
      }
      // Input staging is no longer needed after a successful conversion.
      final staged = job.stagedInputPath;
      if (staged != null && staged.startsWith('$_henkaCache/')) _deleteLocalPath(staged);
      job.stagedInputPath = null;
      _secrets.remove(job.id);
    } else if (wasCancelled) {
      job
        ..status = JobStatus.cancelled
        ..stage = 'Cancelled'
        ..errorCode = 'CANCELLED'
        ..errorMessage = 'Conversion was cancelled.'
        ..outputPath = null
        ..outputBytes = 0
        ..finishedAt = now;
      _deleteLocalPath('$_henkaCache/outputs/${job.id}');
    } else {
      job
        ..status = JobStatus.failed
        ..stage = 'Failed'
        ..errorCode = failureCode ?? 'CONVERT_FAILED'
        ..errorMessage = failureMessage ?? 'Conversion failed.'
        ..outputPath = null
        ..outputBytes = 0
        ..finishedAt = now;
      _deleteLocalPath('$_henkaCache/outputs/${job.id}');
    }
    _addHistory(job);
    _persistQueue();
    _persistHistory();
    _cancelProgressTick();
    _notify();
    if (success) {
      feedback('complete');
    } else if (!wasCancelled) {
      feedback('error');
    }
  }

  Future<void> cancelJob(String id) async {
    final job = jobById(id);
    if (job == null) return;
    if (job.status == JobStatus.queued) {
      _cancelRequested.add(id);
      // _finishJob persists, records history and notifies once.
      await _finishJob(job, failureCode: 'CANCELLED');
      _cancelRequested.remove(id);
      return;
    }
    if (job.status == JobStatus.running) {
      _cancelRequested.add(id);
      if (job.online) {
        _onlineSignals[id]?.cancel();
      } else {
        core.cancelSync(id);
        unawaited(platform.cancelPlatformJob(id));
      }
      job.stage = 'Cancelling…';
      _notify();
    }
  }

  Future<void> retryJob(String id, {bool onlineConsentGiven = false}) async {
    final job = jobById(id);
    if (job == null) return;
    if (!JobStatus.isFinished(job.status) || job.status == JobStatus.done) {
      throw StateError('Only failed or cancelled jobs can be retried.');
    }
    if (job.online) {
      if (!onlineConsentGiven) {
        throw const OnlineConsentException('Confirm the online upload again before retrying.');
      }
      if (!settings.onlineEnabled ||
          parseOnlineEndpoint(settings.onlineEndpoint, allowInsecureLoopback: allowInsecureLoopback) == null) {
        throw const OnlineConsentException('Online processing is not configured or is turned off.');
      }
    }
    job
      ..status = JobStatus.queued
      ..progress = 0
      ..stage = 'Queued'
      ..warnings = []
      ..errorCode = null
      ..errorMessage = null
      ..validation = null
      ..outputBytes = 0
      ..outputPath = null
      ..engine = null
      ..finishedAt = null
      ..savedUri = null
      ..savedName = null;
    history.removeWhere((h) => h.id == id);
    _deleteLocalPath('$_henkaCache/outputs/$id');
    _persistQueue();
    _persistHistory();
    _notify();
    unawaited(_pumpQueue());
  }

  Future<void> removeQueuedJob(String id) async {
    final job = jobById(id);
    if (job == null) return;
    if (job.status == JobStatus.running) return;
    if (job.status != JobStatus.done) {
      _deleteLocalPath(job.stagedInputPath);
      _deleteLocalPath('$_henkaCache/outputs/$id');
    }
    queue.removeWhere((j) => j.id == id);
    _secrets.remove(id);
    _persistQueue();
    _notify();
  }

  Future<void> clearFinishedQueue() async {
    final keep = <ConvertJob>[];
    for (final job in queue) {
      if (!JobStatus.isFinished(job.status)) {
        keep.add(job);
        continue;
      }
      if (job.status != JobStatus.done) {
        _deleteLocalPath(job.stagedInputPath);
        _deleteLocalPath('$_henkaCache/outputs/${job.id}');
        _secrets.remove(job.id);
      }
    }
    queue = keep;
    _persistQueue();
    _notify();
  }

  // ---------------------------------------------------------------------------
  // Output actions: save, share, open
  // ---------------------------------------------------------------------------

  _OutputRef? _lookupOutput(String id) {
    for (final h in history) {
      if (h.id == id) {
        return _OutputRef(path: h.outputPath, name: h.savedName ?? h.outputName, format: h.outputFormat, extract: h.isExtract);
      }
    }
    final job = jobById(id);
    if (job != null) {
      return _OutputRef(path: job.outputPath, name: job.savedName ?? job.outputName, format: job.outputFormat, extract: job.isExtract);
    }
    return null;
  }

  String? _savedUriFor(String id) {
    for (final h in history) {
      if (h.id == id) return h.savedUri;
    }
    return jobById(id)?.savedUri;
  }

  void _updateSaved(String id, String uri, String name) {
    for (final h in history) {
      if (h.id == id) {
        h.savedUri = uri;
        h.savedName = name;
      }
    }
    final job = jobById(id);
    if (job != null) {
      job.savedUri = uri;
      job.savedName = name;
    }
    _persistQueue();
    _persistHistory();
    _notify();
  }

  Future<JobActionResult> saveJob(String id) async {
    final ref = _lookupOutput(id);
    if (ref == null) return const JobActionResult(ok: false, message: 'This item is no longer available.');
    final path = ref.path;
    if (path == null || path.isEmpty) {
      return const JobActionResult(ok: false, message: 'The temporary output is no longer available. Convert again.');
    }
    try {
      if (ref.extract) {
        if (!Directory(path).existsSync()) {
          return const JobActionResult(ok: false, message: 'The temporary extraction folder is no longer available.');
        }
        final result = await platform.saveDirectory(path: path, suggestedName: ref.name);
        if (result == null) return const JobActionResult(ok: false, message: '', cancelled: true);
        _updateSaved(id, result.uri, result.name);
        feedback('saved');
        return JobActionResult(ok: true, message: 'Saved folder "${result.name}"');
      } else {
        if (!File(path).existsSync()) {
          return const JobActionResult(ok: false, message: 'The temporary output is no longer available. Convert again.');
        }
        final result = await platform.saveFile(
          path: path,
          suggestedName: ref.name,
          mime: FormatCatalog.mime(ref.format),
        );
        if (result == null) return const JobActionResult(ok: false, message: '', cancelled: true);
        _updateSaved(id, result.uri, result.name);
        feedback('saved');
        return JobActionResult(ok: true, message: 'Saved as ${result.name}');
      }
    } on PlatformException catch (e) {
      feedback('error');
      return JobActionResult(ok: false, message: e.message ?? 'Could not save the file (${e.code}).');
    }
  }

  Future<JobActionResult> shareJob(String id) async {
    final ref = _lookupOutput(id);
    if (ref == null) return const JobActionResult(ok: false, message: 'This item is no longer available.');
    if (ref.extract) {
      return const JobActionResult(ok: false, message: 'Extracted folders cannot be shared directly. Save the folder, then share from your file manager.');
    }
    final path = ref.path;
    if (path == null || !File(path).existsSync()) {
      return const JobActionResult(ok: false, message: 'The temporary output is no longer available. Convert again.');
    }
    try {
      final shared = await platform.shareFile(path: path, mime: FormatCatalog.mime(ref.format), title: ref.name);
      if (!shared) return const JobActionResult(ok: false, message: 'No app on this device can share this file type.');
      return const JobActionResult(ok: true, message: 'Share sheet opened');
    } on PlatformException catch (e) {
      return JobActionResult(ok: false, message: e.message ?? 'Could not share the file (${e.code}).');
    }
  }

  Future<JobActionResult> openJob(String id) async {
    final ref = _lookupOutput(id);
    if (ref == null) return const JobActionResult(ok: false, message: 'This item is no longer available.');
    if (ref.extract) {
      return const JobActionResult(ok: false, message: 'Save the folder, then open it from your file manager.');
    }
    final mime = FormatCatalog.mime(ref.format);
    try {
      final savedUri = _savedUriFor(id);
      if (savedUri != null && savedUri.isNotEmpty) {
        final opened = await platform.openSavedUri(uri: savedUri, mime: mime);
        if (opened) return const JobActionResult(ok: true, message: 'Opening');
      }
      final path = ref.path;
      if (path != null && File(path).existsSync()) {
        final opened = await platform.openFile(path: path, mime: mime);
        if (opened) return const JobActionResult(ok: true, message: 'Opening');
      }
      return const JobActionResult(ok: false, message: 'No app on this device can open this file type.');
    } on PlatformException catch (e) {
      return JobActionResult(ok: false, message: e.message ?? 'Could not open the file (${e.code}).');
    }
  }

  // ---------------------------------------------------------------------------
  // History and cache cleanup
  // ---------------------------------------------------------------------------

  Future<void> removeHistory(String id) async {
    final record = history.where((h) => h.id == id).firstOrNull;
    if (record == null) return;
    _deleteLocalPath(record.outputPath);
    history.removeWhere((h) => h.id == id);
    final job = jobById(id);
    if (job != null && JobStatus.isFinished(job.status)) {
      queue.removeWhere((j) => j.id == id);
    }
    _secrets.remove(id);
    _persistQueue();
    _persistHistory();
    _notify();
  }

  Future<void> clearHistory() async {
    for (final record in history) {
      _deleteLocalPath(record.outputPath);
    }
    history = [];
    final active = queue.where((j) => !JobStatus.isFinished(j.status)).toList();
    for (final job in queue) {
      if (JobStatus.isFinished(job.status)) {
        _deleteLocalPath('$_henkaCache/outputs/${job.id}');
        _secrets.remove(job.id);
      }
    }
    queue = active;
    _persistQueue();
    _persistHistory();
    _notify();
  }

  Future<void> purgeTemporaryFiles() async {
    if (activeJobId != null) {
      throw StateError('Wait for the active conversion to finish before clearing temporary files.');
    }
    for (final record in history) {
      _deleteLocalPath(record.outputPath);
      record.outputPath = null;
    }
    final keep = <ConvertJob>[];
    for (final job in queue) {
      if (job.status == JobStatus.queued) {
        _deleteLocalPath(job.stagedInputPath);
        job.stagedInputPath = null;
        keep.add(job);
      } else if (job.status == JobStatus.running) {
        keep.add(job);
      }
    }
    queue = keep;
    _deleteLocalPath('$_henkaCache/outputs');
    _deleteLocalPath('$_henkaCache/inputs');
    _deleteLocalPath('$_henkaCache/work');
    _persistQueue();
    _persistHistory();
    _notify();
  }

  /// Deletes only paths inside Henka's own cache directory. Everything else is refused.
  void _deleteLocalPath(String? path) {
    if (path == null || path.isEmpty) return;
    final cacheRoot = _henkaCache;
    if (cacheRoot.length < 8 || !path.startsWith('$cacheRoot/')) return;
    try {
      final type = FileSystemEntity.typeSync(path, followLinks: false);
      if (type == FileSystemEntityType.directory) {
        Directory(path).deleteSync(recursive: true);
      } else if (type == FileSystemEntityType.file) {
        File(path).deleteSync();
      }
    } catch (_) {}
  }

  int _directorySize(String path) {
    var total = 0;
    try {
      final dir = Directory(path);
      if (!dir.existsSync()) return 0;
      for (final entity in dir.listSync(recursive: true, followLinks: false)) {
        if (entity is File) {
          try {
            total += entity.lengthSync();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelProgressTick();
    for (final signal in _onlineSignals.values) {
      signal.cancel();
    }
    super.dispose();
  }
}
