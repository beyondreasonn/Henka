import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/online_client.dart';
import '../models.dart';
import '../state/app_controller.dart';
import 'common.dart';

class BatchScreen extends StatefulWidget {
  const BatchScreen({super.key, required this.items, required this.onShowQueue, this.preferredFormat});
  final List<InspectedFile> items;
  final VoidCallback onShowQueue;
  final String? preferredFormat;

  @override
  State<BatchScreen> createState() => _BatchScreenState();
}

class _BatchScreenState extends State<BatchScreen> {
  late List<InspectedFile> _items;
  List<PlanTarget> _targets = const [];
  String? _selectedFormat;
  ConvertSettings _settings = const ConvertSettings(quality: 88, background: '#FFFFFF');
  bool _online = false;
  bool _submitting = false;
  bool _handedOff = false;
  bool _loaded = false;
  AppController? _controllerRef;
  final Set<String> _enqueuedStagedPaths = {};

  @override
  void initState() {
    super.initState();
    _items = List<InspectedFile>.from(widget.items);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controllerRef = HenkaScope.read(context);
    if (!_loaded) {
      _loaded = true;
      _recompute();
    }
  }

  @override
  void dispose() {
    if (!_handedOff && _controllerRef != null) {
      for (final item in _items) {
        if (!_enqueuedStagedPaths.contains(item.stagedPath)) {
          unawaited(_controllerRef!.discardStaged(item));
        }
      }
    }
    super.dispose();
  }

  AppController get _controller => HenkaScope.read(context);

  List<InspectedFile> get _supportedNow => _items.where((item) => item.detected.supported).toList();
  List<InspectedFile> get _skipped => _items.where((item) => !item.detected.supported).toList();

  List<PlanTarget> _intersectTargets() {
    final supported = _supportedNow;
    if (supported.isEmpty) return const [];
    final controller = _controller;
    List<PlanTarget>? common;
    Map<String, PlanTarget>? firstByFormat;
    for (final item in supported) {
      final targets = controller.targetsFor(item.detected, lossless: _settings.lossless ?? false);
      final byFormat = {for (final t in targets) t.outputFormat: t};
      if (common == null) {
        common = targets;
        firstByFormat = byFormat;
      } else {
        common = common.where((t) => byFormat.containsKey(t.outputFormat)).toList();
      }
    }
    // Keep the first item's planner metadata (label, extension, engine hints) for shared formats.
    return common!.map((t) => firstByFormat![t.outputFormat] ?? t).toList();
  }

  String _defaultFormat(List<PlanTarget> targets) {
    if (targets.isEmpty || _supportedNow.isEmpty) return '';
    final pinned = widget.preferredFormat;
    if (pinned != null && targets.any((t) => t.outputFormat == pinned)) return pinned;
    final first = _supportedNow.first.detected;
    final preferred = <String>[];
    switch (first.category) {
      case 'image':
        preferred.addAll(first.format == 'jpg' ? ['png', 'webp', 'jpg'] : ['jpg', 'png', 'webp']);
      case 'document':
        preferred.addAll(['pdf', 'html', 'xlsx', 'csv']);
      case 'audio':
        preferred.addAll(['mp3', 'wav', 'flac']);
      case 'video':
        preferred.addAll(['mp4', 'webm', 'mp3']);
      case 'archive':
        preferred.addAll(['zip', 'tar', 'tgz', 'extract']);
    }
    for (final format in preferred) {
      if (targets.any((t) => t.outputFormat == format)) return format;
    }
    return targets.first.outputFormat;
  }

  bool _onlineAllowed(String? format) {
    final controller = _controller;
    if (format == null || !controller.settings.onlineEnabled) return false;
    if (parseOnlineEndpoint(controller.settings.onlineEndpoint, allowInsecureLoopback: controller.allowInsecureLoopback) == null) return false;
    PlanTarget? target;
    for (final t in _targets) {
      if (t.outputFormat == format) target = t;
    }
    if (target == null) return false;
    final supported = _supportedNow;
    if (supported.isEmpty) return false;
    for (final item in supported) {
      if (!controller.targetSupportsOnline(item.detected, target, _settings)) return false;
    }
    return true;
  }

  void _recompute({String? keepFormat}) {
    final targets = _intersectTargets();
    final wanted = keepFormat ?? _selectedFormat;
    String? next;
    if (targets.isNotEmpty) {
      next = wanted != null && targets.any((t) => t.outputFormat == wanted) ? wanted : _defaultFormat(targets);
    }
    _targets = targets;
    _selectedFormat = next;
    if (!_onlineAllowed(next)) _online = false;
  }

  PlanTarget? get _target {
    for (final t in _targets) {
      if (t.outputFormat == _selectedFormat) return t;
    }
    return null;
  }

  void _removeItem(InspectedFile item) {
    if (_submitting) return;
    setState(() {
      _items.remove(item);
      _recompute(keepFormat: _selectedFormat);
    });
    unawaited(_controller.discardStaged(item));
  }

  void _setLossless(bool value) {
    setState(() {
      _settings = _settings.withLossless(value);
      _recompute(keepFormat: _selectedFormat);
    });
  }

  int get _fileCount => _supportedNow.length;

  Future<void> _submit() async {
    if (_submitting) return;
    final controller = _controller;
    final target = _target;
    final supported = _supportedNow;
    if (target == null || supported.isEmpty) return;
    final format = target.outputFormat;
    final ext = target.outputExtension.isNotEmpty ? target.outputExtension : format;
    // Confirm every file is still supported by the Rust planner with the chosen options.
    for (final item in supported) {
      final plan = controller.planFor(item.detected, target, _settings);
      if (!plan.supported) {
        showSnack(context, '${item.picked.name} cannot be converted to ${target.outputLabel}: ${plan.reason}');
        return;
      }
      if (_online && plan.engine != 'rust') {
        showSnack(context, 'This target cannot run online. Turn off "Process online" or pick another format.');
        return;
      }
      if (format == 'extract' && item.detected.limitations.any((note) => note.toLowerCase().contains('encrypted'))) {
        showSnack(context, '${item.picked.name} appears to be encrypted. Convert encrypted archives one at a time from Home so you can enter the password on-device.');
        return;
      }
    }
    if (_online) {
      final allowed = _onlineAllowed(format);
      if (!allowed) {
        showSnack(context, 'Not every file in this batch can be converted online. Turn off "Process online".');
        return;
      }
      final consent = await showOnlineConsentDialog(
        context,
        fileNames: supported.map((i) => i.picked.name).toList(),
        endpoint: controller.settings.onlineEndpoint,
        outputSummary: '${supported.length} conversions to ${target.outputLabel}',
        allowInsecureLoopback: controller.allowInsecureLoopback,
      );
      if (!consent || !mounted) return;
    }
    setState(() => _submitting = true);
    final now = DateTime.now().millisecondsSinceEpoch;
    final jobs = <ConvertJob>[];
    for (final item in supported) {
      final d = item.detected;
      jobs.add(ConvertJob(
        id: newId('job'),
        inputUri: item.picked.uri,
        inputName: item.picked.name,
        stagedInputPath: item.stagedPath,
        inputFormat: d.format,
        inputLabel: d.label,
        category: d.category,
        outputFormat: format,
        outputLabel: target.outputLabel,
        outputExtension: target.outputExtension,
        outputName: FormatCatalog.suggestedOutputName(item.picked.name, format, ext),
        animated: d.animated,
        pages: d.pages,
        inputBytes: item.picked.size,
        settings: _settings,
        operation: format == 'extract' ? 'extract' : null,
        online: _online,
        createdAt: now,
      ));
    }
    try {
      await controller.enqueueJobs(jobs, onlineConsentGiven: _online);
    } on OnlineConsentException catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        showSnack(context, e.message);
      }
      return;
    } catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        showSnack(context, 'Could not queue these conversions: $e');
      }
      return;
    }
    if (!mounted) return;
    _handedOff = true;
    _enqueuedStagedPaths.addAll(supported.map((i) => i.stagedPath));
    final queuedCount = jobs.where((j) => controller.jobById(j.id) != null).length;
    showSnack(context, queuedCount == 1 ? '1 file queued' : '$queuedCount files queued');
    widget.onShowQueue();
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      selector: (controller) => [
        controller.settings.onlineEnabled,
        controller.settings.onlineEndpoint,
      ].join('|'),
      builder: (context, _, _) => _buildScreen(context),
    );
  }

  Widget _buildScreen(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final target = _target;
    final skipped = _skipped;
    final canSubmit = target != null && _supportedNow.isNotEmpty && !_submitting;
    final host = parseOnlineEndpoint(_controller.settings.onlineEndpoint, allowInsecureLoopback: _controller.allowInsecureLoopback);
    final onlinePossible = _onlineAllowed(target?.outputFormat);
    final warnings = <String>{
      for (final item in _supportedNow) ...item.detected.warnings,
      if (target != null) for (final item in _supportedNow) ..._controller.planFor(item.detected, target, _settings).limitations,
    }.toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Batch convert'),
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: _submitting ? null : () => Navigator.of(context).maybePop(),
        ),
      ),
      bottomNavigationBar: canSubmit
          ? SafeArea(
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 14),
              child: FilledButton.icon(
                onPressed: _submit,
                icon: _submitting
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                    : Icon(_online ? Icons.cloud_upload_rounded : Icons.auto_fix_high_rounded, size: 19),
                label: Text(_submitting
                    ? 'Queuing…'
                    : (_online ? 'Upload $_fileCount files' : 'Convert $_fileCount file${_fileCount == 1 ? '' : 's'}')),
                style: FilledButton.styleFrom(minimumSize: const Size(double.infinity, 54)),
              ),
            )
          : null,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
        children: [
          Row(
            children: [
              FormatTile(format: 'extract', size: 46),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${_items.length} selected', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800)),
                    Text(
                      _supportedNow.isEmpty ? 'No supported files in this batch' : '${_supportedNow.length} ready${skipped.isEmpty ? '' : ' · ${skipped.length} unsupported'}',
                      style: theme.textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (skipped.isNotEmpty) ...[
            InfoBanner(
              icon: Icons.info_outline_rounded,
              color: scheme.error,
              text: '${skipped.length} unsupported file${skipped.length == 1 ? ' is' : 's are'} skipped and will not be converted: ${skipped.map((e) => e.picked.name).join(', ')}.',
            ),
            const SizedBox(height: 14),
          ],
          Container(
            decoration: BoxDecoration(
              color: theme.cardTheme.color ?? scheme.surface,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(color: scheme.outlineVariant),
            ),
            child: Column(
              children: [
                for (var i = 0; i < _items.length; i++) ...[
                  if (i > 0) const Divider(height: 1, indent: 16, endIndent: 16),
                  _BatchFileRow(
                    item: _items[i],
                    onRemove: _submitting ? null : () => _removeItem(_items[i]),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 20),
          if (_supportedNow.isEmpty) ...[
            const SizedBox(height: 12),
            EmptyState(
              icon: Icons.folder_off_outlined,
              title: 'Nothing convertible here',
              message: 'None of the selected file types are supported by Henka yet. Pick different files, or convert one at a time from Home.',
              action: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.arrow_back_rounded),
                label: const Text('Choose different files'),
              ),
            ),
          ] else if (_targets.isEmpty) ...[
            InfoBanner(
              icon: Icons.block_rounded,
              color: scheme.error,
              text: 'These files have no common supported output format. Remove a file or convert them one at a time from Home.',
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    'Convert all to',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    '${_targets.length} shared format${_targets.length == 1 ? '' : 's'}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.end,
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            RecipientChips(
              items: _targets.map((t) => t.outputFormat).toList(),
              selected: _selectedFormat ?? '',
              onChanged: (format) => setState(() {
                _selectedFormat = format;
                if (!_onlineAllowed(format)) _online = false;
              }),
              labelFor: (format) {
                for (final t in _targets) {
                  if (t.outputFormat == format) return t.outputFormat == 'extract' ? 'Extract files' : t.outputLabel;
                }
                return FormatCatalog.label(format);
              },
            ),
            if (target != null) ...[
              const SizedBox(height: 14),
              InfoBanner(
                icon: Icons.lock_outline_rounded,
                text: 'Every file uses the same target and options. Output names are generated automatically — rename individual files after conversion or before saving.',
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                decoration: BoxDecoration(
                  color: theme.cardTheme.color ?? scheme.surface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: scheme.outlineVariant),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(Icons.tune_rounded, size: 18, color: scheme.primary),
                        const SizedBox(width: 8),
                        Text('Batch options', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, fontSize: 15)),
                      ],
                    ),
                    if ((['jpg', 'webp'].contains(target.outputFormat) && !(_settings.lossless ?? false)) || (target.outputFormat == 'ogg' && _supportedNow.every((i) => i.detected.category == 'audio' || i.detected.category == 'video'))) ...[
                      const SizedBox(height: 12),
                      Row(
                        children: [
                          Text('Quality', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                          const Spacer(),
                          Text('${_settings.quality ?? 88}%', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, color: scheme.primary)),
                        ],
                      ),
                      Slider(
                        value: (_settings.quality ?? 88).toDouble(),
                        min: 40,
                        max: 100,
                        divisions: 12,
                        label: '${_settings.quality ?? 88}%',
                        onChanged: _submitting ? null : (value) => setState(() => _settings = _settings.copyWith(quality: value.round())),
                      ),
                    ],
                    if (target.outputFormat == 'webp' || (_supportedNow.every((i) => i.detected.category == 'image') && target.outputFormat == 'png'))
                      Material(
                        color: Colors.transparent,
                        child: SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text('Lossless', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                          subtitle: Text('Keep every pixel exact; output may be larger.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                          value: _settings.lossless ?? false,
                          onChanged: _submitting ? null : _setLossless,
                        ),
                      ),
                    if (_supportedNow.every((i) => i.detected.category == 'image') &&
                        FormatCatalog.imageResizeFormats.contains(target.outputFormat) &&
                        (target.outputFormat != 'webp' || (_settings.lossless ?? false))) ...[
                      const SizedBox(height: 8),
                      _BatchOptionHeading(
                        label: 'Long edge',
                        value: _settings.maxWidth == null ? 'Original' : '${_settings.maxWidth} px',
                      ),
                      const SizedBox(height: 8),
                      _BatchOptionChips<int?>(
                        items: const [null, 2048, 1280, 800],
                        selected: (_settings.maxWidth != null && _settings.maxWidth == _settings.maxHeight) ? _settings.maxWidth : null,
                        labelFor: (value) => value == null ? 'Original' : '${value}px',
                        onChanged: _submitting
                            ? null
                            : (value) => setState(() => _settings = value == null
                                ? _settings.copyWith(clearMaxWidth: true, clearMaxHeight: true)
                                : _settings.copyWith(maxWidth: value, maxHeight: value)),
                      ),
                    ],
                    if (FormatCatalog.audioBitrateFormats.contains(target.outputFormat) &&
                        _supportedNow.every((i) => i.detected.category == 'audio' || i.detected.category == 'video')) ...[
                      const SizedBox(height: 8),
                      _BatchOptionHeading(
                        label: 'Bitrate',
                        value: _settings.bitrateKbps == null ? 'Auto' : '${_settings.bitrateKbps} kbps',
                      ),
                      const SizedBox(height: 8),
                      _BatchOptionChips<int?>(
                        items: const [null, 96, 128, 192, 256, 320],
                        selected: _settings.bitrateKbps,
                        labelFor: (value) => value == null ? 'Auto' : '$value kbps',
                        onChanged: _submitting
                            ? null
                            : (value) => setState(() => _settings = value == null ? _settings.copyWith(clearBitrate: true) : _settings.copyWith(bitrateKbps: value)),
                      ),
                    ],
                    if (FormatCatalog.videoResizeFormats.contains(target.outputFormat) &&
                        _supportedNow.every((i) => i.detected.category == 'video')) ...[
                      const SizedBox(height: 8),
                      _BatchOptionHeading(
                        label: 'Resolution',
                        value: _settings.width == null || _settings.height == null ? 'Original' : _batchResolutionLabel('${_settings.width}x${_settings.height}'),
                      ),
                      const SizedBox(height: 8),
                      _BatchOptionChips<String?>(
                        items: const [null, '1920x1080', '1280x720', '854x480'],
                        selected: _settings.width == null || _settings.height == null ? null : '${_settings.width}x${_settings.height}',
                        labelFor: (value) => value == null ? 'Original' : _batchResolutionLabel(value),
                        onChanged: _submitting
                            ? null
                            : (value) {
                                if (value == null) {
                                  setState(() => _settings = _settings.copyWith(clearWidth: true, clearHeight: true));
                                  return;
                                }
                                final parts = value.split('x');
                                setState(() => _settings = _settings.copyWith(width: int.parse(parts[0]), height: int.parse(parts[1])));
                              },
                      ),
                    ],
                    if (_supportedNow.every((i) => i.detected.category == 'archive') && (target.outputFormat == 'zip' || target.outputFormat == 'tgz')) ...[
                      const SizedBox(height: 8),
                      _BatchOptionHeading(
                        label: 'Compression',
                        value: (_settings.compressionLevel ?? 6) <= 3 ? 'Fast' : ((_settings.compressionLevel ?? 6) >= 8 ? 'Smaller' : 'Balanced'),
                      ),
                      const SizedBox(height: 8),
                      _BatchOptionChips<int>(
                        items: const [1, 6, 9],
                        selected: (_settings.compressionLevel ?? 6) <= 3 ? 1 : ((_settings.compressionLevel ?? 6) >= 8 ? 9 : 6),
                        labelFor: (value) => value == 1 ? 'Fast' : (value == 9 ? 'Smaller' : 'Balanced'),
                        onChanged: _submitting ? null : (value) => setState(() => _settings = _settings.copyWith(compressionLevel: value)),
                      ),
                    ],
                    if (target.outputFormat == 'extract') ...[
                      const SizedBox(height: 8),
                      Text(
                        'Each archive is extracted into its own safely named folder. Encrypted archives are not supported in batch mode — convert those one at a time to enter a password on-device.',
                        style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                      ),
                    ],
                    const SizedBox(height: 4),
                  ],
                ),
              ),
              if (_controller.settings.onlineEnabled) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.fromLTRB(14, 8, 8, 8),
                  decoration: BoxDecoration(
                    color: (_online ? scheme.secondary : scheme.surfaceContainerHighest).withValues(alpha: _online ? 0.10 : 0.55),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(color: _online ? scheme.secondary.withValues(alpha: 0.35) : scheme.outlineVariant),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.cloud_outlined, size: 21, color: _online ? scheme.secondary : scheme.onSurfaceVariant),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Process online', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                            Text(
                              onlinePossible && host != null
                                  ? 'All $_fileCount files upload to ${endpointHostLabel(host)} over HTTPS'
                                  : 'Not available for this batch or target',
                              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                            ),
                          ],
                        ),
                      ),
                      Switch(
                        value: _online && onlinePossible,
                        onChanged: onlinePossible && !_submitting ? (value) => setState(() => _online = value) : null,
                      ),
                    ],
                  ),
                ),
              ],
              if (warnings.isNotEmpty) ...[
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(15),
                  decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.28), borderRadius: BorderRadius.circular(18)),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Good to know', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 13)),
                      const SizedBox(height: 7),
                      ...warnings.take(5).map((note) => Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: Container(width: 4, height: 4, decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle)),
                                ),
                                const SizedBox(width: 8),
                                Expanded(child: Text(note, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface))),
                              ],
                            ),
                          )),
                    ],
                  ),
                ),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

class _BatchFileRow extends StatelessWidget {
  const _BatchFileRow({required this.item, required this.onRemove});
  final InspectedFile item;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final d = item.detected;
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 6, 11),
      child: Row(
        children: [
          FormatTile(format: d.format, category: d.category, size: 40),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.picked.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                const SizedBox(height: 2),
                Text(
                  d.supported ? '${d.label} · ${FormatCatalog.formatBytes(item.picked.size)}' : 'Unsupported · skipped',
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5, color: d.supported ? scheme.onSurfaceVariant : scheme.error),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Remove from batch',
            onPressed: onRemove,
            icon: Icon(Icons.close_rounded, size: 20, color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}


String _batchResolutionLabel(String value) {
  switch (value) {
    case '1920x1080':
      return '1080p';
    case '1280x720':
      return '720p';
    case '854x480':
      return '480p';
    default:
      return value;
  }
}

class _BatchOptionHeading extends StatelessWidget {
  const _BatchOptionHeading({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Row(
      children: [
        Text(label, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
        const Spacer(),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
          decoration: BoxDecoration(color: scheme.primaryContainer, borderRadius: BorderRadius.circular(999)),
          child: Text(value, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: scheme.onPrimaryContainer)),
        ),
      ],
    );
  }
}

class _BatchOptionChips<T> extends StatelessWidget {
  const _BatchOptionChips({required this.items, required this.selected, required this.labelFor, required this.onChanged});
  final List<T> items;
  final T selected;
  final String Function(T value) labelFor;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Wrap(
      spacing: 7,
      runSpacing: 6,
      children: [
        for (final item in items)
          ChoiceChip(
            label: Text(labelFor(item)),
            selected: item == selected,
            onSelected: onChanged == null ? null : (_) => onChanged!(item),
            showCheckmark: false,
            visualDensity: VisualDensity.compact,
            selectedColor: scheme.primaryContainer,
            labelStyle: TextStyle(
              color: item == selected ? scheme.onPrimaryContainer : scheme.onSurface,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
            side: BorderSide(color: item == selected ? scheme.secondary.withValues(alpha: 0.45) : scheme.outlineVariant),
          ),
      ],
    );
  }
}
