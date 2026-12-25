import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/online_client.dart';
import '../models.dart';
import '../state/app_controller.dart';
import 'common.dart';

class ConvertScreen extends StatefulWidget {
  const ConvertScreen({super.key, required this.inspected, required this.onShowQueue, this.preferredFormat});
  final InspectedFile inspected;
  final VoidCallback onShowQueue;
  final String? preferredFormat;

  @override
  State<ConvertScreen> createState() => _ConvertScreenState();
}

class _ConvertScreenState extends State<ConvertScreen> {
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  bool _loaded = false;
  bool _submitting = false;
  String? _loadError;
  String? _selectedFormat;
  List<PlanTarget> _targets = const [];
  ConvertSettings _settings = const ConvertSettings(quality: 88, background: '#FFFFFF', pageSize: 'a4', orientation: 'portrait');
  bool _online = false;
  bool _obscurePassword = true;
  bool _handedOff = false;
  AppController? _controllerRef;

  DetectedFile get _detected => widget.inspected.detected;
  AppController get _controller => HenkaScope.read(context);

  PlanTarget? get _target {
    for (final target in _targets) {
      if (target.outputFormat == _selectedFormat) return target;
    }
    return null;
  }

  String get _extension {
    final target = _target;
    if (target == null) return '';
    return target.outputExtension.isNotEmpty ? target.outputExtension : target.outputFormat;
  }

  ConvertSettings get _effectiveSettings {
    final secret = _passwordController.text;
    return secret.isEmpty ? _settings : _settings.withPassword(secret);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _controllerRef = HenkaScope.read(context);
    if (!_loaded) {
      _loaded = true;
      _loadTargets(initial: true);
    }
  }

  @override
  void dispose() {
    if (!_handedOff && _controllerRef != null) {
      unawaited(_controllerRef!.discardStaged(widget.inspected));
    }
    _nameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  String _defaultTarget(List<PlanTarget> targets) {
    final pinned = widget.preferredFormat;
    if (pinned != null && targets.any((t) => t.outputFormat == pinned)) return pinned;
    final preferred = <String>[];
    switch (_detected.category) {
      case 'image':
        preferred.addAll(_detected.format == 'jpg' ? ['png', 'webp'] : ['jpg', 'png']);
      case 'document':
        if (['md', 'txt', 'html'].contains(_detected.format)) {
          preferred.addAll(['pdf', 'html']);
        } else {
          preferred.addAll(['xlsx', 'csv', 'html']);
        }
      case 'audio':
        preferred.addAll(_detected.format == 'mp3' ? ['wav', 'flac'] : ['mp3', 'wav']);
      case 'video':
        preferred.addAll(['mp4', 'webm', 'mp3']);
      case 'archive':
        preferred.addAll(_detected.format == 'zip' ? ['tar', 'tgz'] : ['zip', 'tgz']);
    }
    for (final format in preferred) {
      if (targets.any((t) => t.outputFormat == format)) return format;
    }
    return targets.first.outputFormat;
  }

  void _loadTargets({bool initial = false, String? keepFormat}) {
    List<PlanTarget> targets;
    try {
      targets = _controller.targetsFor(_detected, lossless: _settings.lossless ?? false);
    } catch (e) {
      setState(() {
        _targets = const [];
        _loadError = 'Could not load the available formats: $e';
      });
      return;
    }
    final wanted = keepFormat ?? _selectedFormat;
    final hasWanted = wanted != null && targets.any((t) => t.outputFormat == wanted);
    final nextFormat = targets.isEmpty ? null : (hasWanted ? wanted : (initial ? _defaultTarget(targets) : _defaultTarget(targets)));
    setState(() {
      _targets = targets;
      _selectedFormat = nextFormat;
      _loadError = null;
      if (!_onlineAllowedFor(nextFormat)) _online = false;
      _syncSuggestedName();
    });
  }

  void _syncSuggestedName() {
    final target = _target;
    if (target == null) return;
    _nameController.text = _controller.suggestedOutputName(widget.inspected.picked.name, target.outputFormat, target.outputExtension);
  }

  bool _onlineAllowedFor(String? format) {
    if (format == null) return false;
    if (!_controller.settings.onlineEnabled) return false;
    if (parseOnlineEndpoint(_controller.settings.onlineEndpoint, allowInsecureLoopback: _controller.allowInsecureLoopback) == null) return false;
    PlanTarget? target;
    for (final item in _targets) {
      if (item.outputFormat == format) target = item;
    }
    if (target == null) return false;
    return _controller.targetSupportsOnline(_detected, target, _effectiveSettings);
  }

  void _selectTarget(String format) {
    setState(() {
      _selectedFormat = format;
      if (!_onlineAllowedFor(format)) _online = false;
      _syncSuggestedName();
    });
  }

  void _setLossless(bool value) {
    final keep = _selectedFormat;
    setState(() => _settings = _settings.withLossless(value));
    _loadTargets(keepFormat: keep);
  }

  void _applyPreset(ConversionPreset preset) {
    final controller = _controller;
    controller.feedback('select');
    setState(() {
      _settings = _settings.withPreset(preset);
      _selectedFormat = preset.targetFormat;
    });
    _loadTargets(keepFormat: preset.targetFormat);
    showSnack(context, 'Applied "${preset.name}"');
  }

  Future<void> _savePreset() async {
    final target = _target;
    if (target == null) return;
    final controller = _controller;
    final nameController = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save preset'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Keep these ${target.outputLabel} options for one-tap reuse.',
              style: Theme.of(ctx).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            TextField(
              controller: nameController,
              autofocus: true,
              maxLength: 32,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(labelText: 'Preset name', hintText: 'e.g. Small for sharing', counterText: ''),
              onSubmitted: (value) => Navigator.of(ctx).pop(value),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(nameController.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    nameController.dispose();
    if (name == null || !mounted) return;
    try {
      final preset = await controller.savePreset(name: name, targetFormat: target.outputFormat, options: _settings);
      if (!mounted) return;
      controller.feedback('saved');
      showSnack(context, 'Preset "${preset.name}" saved');
    } on FormatException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not save this preset: $e');
    }
  }

  Future<void> _deletePreset(ConversionPreset preset) async {
    final controller = _controller;
    controller.feedback('tap');
    await controller.deletePreset(preset.id);
    if (mounted) showSnack(context, 'Preset "${preset.name}" removed');
  }

  String _cleanOutputName() {
    final target = _target!;
    final ext = _extension;
    var name = _nameController.text.trim().split('/').last.split('\\').last;
    if (target.outputFormat == 'extract') {
      name = name.isEmpty ? _controller.suggestedOutputName(widget.inspected.picked.name, 'extract', '') : name;
      if (name.length > 100) name = name.substring(0, 100);
      return name;
    }
    if (name.isEmpty) name = _controller.suggestedOutputName(widget.inspected.picked.name, target.outputFormat, ext);
    if (!name.toLowerCase().endsWith('.${ext.toLowerCase()}')) name = '$name.$ext';
    if (name.length > 110) name = '${name.substring(0, 110 - ext.length - 1)}.$ext';
    return name;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final controller = _controller;
    final target = _target;
    if (target == null) return;
    final settings = _effectiveSettings;
    final plan = controller.planFor(_detected, target, settings);
    if (!plan.supported) {
      showSnack(context, plan.reason.isEmpty ? 'This conversion is not supported.' : plan.reason);
      return;
    }
    final outputName = _cleanOutputName();
    final outputSummary = '${_detected.label} → ${target.outputLabel}';
    if (_online) {
      if (!controller.targetSupportsOnline(_detected, target, settings) || plan.engine != 'rust') {
        showSnack(context, 'This conversion cannot run online. Turn off "Process online" to convert on this device.');
        return;
      }
      final consent = await showOnlineConsentDialog(
        context,
        fileNames: [widget.inspected.picked.name],
        endpoint: controller.settings.onlineEndpoint,
        outputSummary: outputSummary,
        allowInsecureLoopback: controller.allowInsecureLoopback,
      );
      if (!consent || !mounted) return;
    }

    setState(() => _submitting = true);
    final job = ConvertJob(
      id: newId('job'),
      inputUri: widget.inspected.picked.uri,
      inputName: widget.inspected.picked.name,
      stagedInputPath: widget.inspected.stagedPath,
      inputFormat: _detected.format,
      inputLabel: _detected.label,
      category: _detected.category,
      outputFormat: target.outputFormat,
      outputLabel: target.outputLabel,
      outputExtension: target.outputExtension,
      outputName: outputName,
      animated: _detected.animated,
      pages: _detected.pages,
      inputBytes: widget.inspected.picked.size,
      settings: settings,
      operation: target.outputFormat == 'extract' ? 'extract' : null,
      online: _online,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );
    try {
      await controller.enqueueJobs([job], onlineConsentGiven: _online);
    } on OnlineConsentException catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        showSnack(context, e.message);
      }
      return;
    } catch (e) {
      if (mounted) {
        setState(() => _submitting = false);
        showSnack(context, 'Could not queue this conversion: $e');
      }
      return;
    }
    if (!mounted) return;
    _handedOff = true;
    showSnack(context, _online ? 'Queued for online conversion' : 'Queued for conversion');
    widget.onShowQueue();
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      selector: (controller) => [
        controller.settings.onlineEnabled,
        controller.settings.onlineEndpoint,
        controller.settings.favoriteFormats.join(','),
        controller.settings.presets.map((p) => '${p.id}:${p.name}:${p.targetFormat}:${p.quality}:${p.lossless}:${p.maxEdge}:${p.bitrateKbps}:${p.width}:${p.height}:${p.pageSize}:${p.orientation}').join(','),
      ].join('|'),
      builder: (context, _, _) => _buildScreen(context),
    );
  }

  Widget _buildScreen(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final target = _target;
    final plan = target == null ? null : _controller.planFor(_detected, target, _effectiveSettings);
    final onlinePossible = target != null && _onlineAllowedFor(target.outputFormat);
    final host = parseOnlineEndpoint(_controller.settings.onlineEndpoint, allowInsecureLoopback: _controller.allowInsecureLoopback);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Convert file'),
        leading: IconButton(
          tooltip: 'Back',
          icon: const Icon(Icons.arrow_back_rounded),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      bottomNavigationBar: _targets.isEmpty
          ? null
          : SafeArea(
              minimum: const EdgeInsets.fromLTRB(20, 8, 20, 14),
              child: FilledButton.icon(
                onPressed: _submitting || target == null ? null : _submit,
                icon: _submitting
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                    : Icon(_online ? Icons.cloud_upload_rounded : Icons.auto_fix_high_rounded, size: 19),
                label: Text(_submitting ? 'Queuing…' : (_online ? 'Upload & convert' : 'Convert on device')),
                style: FilledButton.styleFrom(minimumSize: const Size(double.infinity, 54)),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 6, 20, 28),
        children: [
          _FileSummary(inspected: widget.inspected),
          const SizedBox(height: 18),
          if (!_detected.supported) ...[
            InfoBanner(
              icon: Icons.block_rounded,
              color: scheme.error,
              text: _detected.limitations.isNotEmpty
                  ? _detected.limitations.join('\n')
                  : 'Henka cannot convert this file type yet. Unsupported conversions are never offered.',
            ),
            const SizedBox(height: 16),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).maybePop(),
              icon: const Icon(Icons.file_open_outlined),
              label: const Text('Choose a different file'),
            ),
          ] else if (_loadError != null) ...[
            InfoBanner(icon: Icons.error_outline_rounded, color: scheme.error, text: _loadError!),
          ] else if (_targets.isEmpty) ...[
            InfoBanner(
              icon: Icons.info_outline_rounded,
              text: 'No supported output formats are available for ${_detected.label} in this state.'
                      '${_detected.limitations.isNotEmpty ? '\n${_detected.limitations.join('\n')}' : ''}',
            ),
          ] else ...[
            Row(
              children: [
                Expanded(
                  child: _FieldLabel('Convert to', trailing: '${_targets.length} supported target${_targets.length == 1 ? '' : 's'}'),
                ),
                if (_selectedFormat != null && FormatCatalog.favoriteFormats.contains(_selectedFormat))
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      tooltip: _controller.isFavoriteFormat(_selectedFormat!)
                          ? 'Unpin ${FormatCatalog.label(_selectedFormat!)} from Home'
                          : 'Pin ${FormatCatalog.label(_selectedFormat!)} to Home',
                      onPressed: () {
                        _controller.feedback('tap');
                        _controller.toggleFavoriteFormat(_selectedFormat!);
                      },
                      icon: Icon(
                        _controller.isFavoriteFormat(_selectedFormat!) ? Icons.star_rounded : Icons.star_outline_rounded,
                        color: _controller.isFavoriteFormat(_selectedFormat!) ? scheme.secondary : scheme.onSurfaceVariant,
                        size: 22,
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            RecipientChips(
              items: _targets.map((t) => t.outputFormat).toList(),
              selected: _selectedFormat ?? '',
              onChanged: _selectTarget,
              labelFor: (format) {
                for (final t in _targets) {
                  if (t.outputFormat == format) return t.outputFormat == 'extract' ? 'Extract files' : t.outputLabel;
                }
                return FormatCatalog.label(format);
              },
            ),
            if (target != null && plan != null) ...[
              const SizedBox(height: 14),
              _PlanStrip(plan: plan),
              const SizedBox(height: 16),
              _PresetBar(
                presets: _controller.presetsFor(target.outputFormat),
                onApply: _applyPreset,
                onDelete: _deletePreset,
                onSave: _savePreset,
              ),
              const SizedBox(height: 14),
              _OptionsCard(
                detected: _detected,
                target: target,
                plan: plan,
                settings: _settings,
                onChanged: (value) => setState(() => _settings = value),
                onLosslessChanged: _setLossless,
              ),
              if (_detected.category == 'archive') ...[
                const SizedBox(height: 14),
                TextField(
                  controller: _passwordController,
                  obscureText: _obscurePassword,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) {
                    if (_online) setState(() => _online = false);
                  },
                  decoration: InputDecoration(
                    labelText: 'Archive password (optional)',
                    helperText: 'Kept in memory only. Never saved, logged or uploaded.',
                    prefixIcon: const Icon(Icons.key_outlined),
                    suffixIcon: IconButton(
                      tooltip: _obscurePassword ? 'Show password' : 'Hide password',
                      icon: Icon(_obscurePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                      onPressed: () => setState(() => _obscurePassword = !_obscurePassword),
                    ),
                  ),
                ),
              ],
              const SizedBox(height: 20),
              _FieldLabel('Output file name', trailing: target.outputFormat == 'extract' ? 'Creates a new folder' : null),
              const SizedBox(height: 8),
              TextField(
                controller: _nameController,
                textInputAction: TextInputAction.done,
                maxLength: 110,
                decoration: InputDecoration(
                  counterText: '',
                  prefixIcon: Icon(iconForFormat(target.outputFormat, category: _detected.category), size: 20),
                  hintText: 'name.${_extension.isEmpty ? 'bin' : _extension}',
                ),
              ),
              const SizedBox(height: 6),
              Text(
                target.outputFormat == 'extract'
                    ? 'Files are extracted into one safely named subfolder and stay in Henka\'s private cache until you save them.'
                    : 'Stays in Henka\'s private cache until you save or share it.',
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
              ),
              if (_controller.settings.onlineEnabled) ...[
                const SizedBox(height: 20),
                _OnlineCard(
                  possible: onlinePossible,
                  online: _online,
                  hostLabel: host == null ? 'Not configured' : endpointHostLabel(host),
                  onChanged: (value) => setState(() => _online = value),
                ),
              ],
              if (plan.limitations.isNotEmpty) ...[
                const SizedBox(height: 18),
                _NotesList(title: 'Good to know', notes: [...plan.limitations, ..._detected.warnings]),
              ] else if (_detected.warnings.isNotEmpty) ...[
                const SizedBox(height: 18),
                _NotesList(title: 'Good to know', notes: _detected.warnings),
              ],
            ],
          ],
        ],
      ),
    );
  }
}

class _FieldLabel extends StatelessWidget {
  const _FieldLabel(this.text, {this.trailing});
  final String text;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800),
          ),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              trailing!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.end,
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
            ),
          ),
        ],
      ],
    );
  }
}

class _FileSummary extends StatelessWidget {
  const _FileSummary({required this.inspected});
  final InspectedFile inspected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final detected = inspected.detected;
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: theme.cardTheme.color ?? scheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Row(
        children: [
          FormatTile(format: detected.format, category: detected.category, size: 52),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(inspected.picked.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, fontSize: 15.5)),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(detected.label, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.onSurface, fontSize: 12)),
                    Text('·', style: theme.textTheme.bodySmall),
                    Text(FormatCatalog.formatBytes(inspected.picked.size), style: theme.textTheme.bodySmall?.copyWith(fontSize: 12)),
                    if (detected.animated) _MiniTag(text: 'Animated'),
                    if (detected.pages > 1) _MiniTag(text: '${detected.pages} pages'),
                    if (!detected.supported) _MiniTag(text: 'Unsupported', danger: true),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _MiniTag extends StatelessWidget {
  const _MiniTag({required this.text, this.danger = false});
  final String text;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = danger ? scheme.error : scheme.primary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(999)),
      child: Text(text, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
    );
  }
}

class _PlanStrip extends StatelessWidget {
  const _PlanStrip({required this.plan});
  final PlanResult plan;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(color: scheme.surfaceContainerHighest.withValues(alpha: 0.55), borderRadius: BorderRadius.circular(16)),
      child: Row(
        children: [
          Icon(Icons.lock_outline_rounded, size: 19, color: scheme.primary),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${plan.inputFormat.toUpperCase()} → ${plan.outputFormat == 'extract' ? 'folder' : plan.outputFormat.toUpperCase()}', style: Theme.of(context).textTheme.titleSmall?.copyWith(fontSize: 13, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text('On-device by default · no upload', style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 11.5)),
              ],
            ),
          ),
          if (plan.reason.isNotEmpty)
            Tooltip(
              message: plan.reason,
              child: Icon(Icons.info_outline_rounded, size: 18, color: scheme.onSurfaceVariant),
            ),
        ],
      ),
    );
  }
}

class _PresetBar extends StatelessWidget {
  const _PresetBar({required this.presets, required this.onApply, required this.onDelete, required this.onSave});
  final List<ConversionPreset> presets;
  final ValueChanged<ConversionPreset> onApply;
  final ValueChanged<ConversionPreset> onDelete;
  final VoidCallback onSave;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
      decoration: BoxDecoration(
        color: theme.cardTheme.color ?? scheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.bookmark_outline_rounded, size: 17, color: scheme.primary),
              const SizedBox(width: 7),
              Expanded(
                child: Text('Presets', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 13.5)),
              ),
              TextButton.icon(
                onPressed: onSave,
                icon: const Icon(Icons.add_rounded, size: 17),
                label: const Text('Save preset'),
                style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              ),
            ],
          ),
          if (presets.isEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 2),
              child: Text(
                'Tune the options below, then keep them as a preset for one-tap reuse.',
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
              ),
            )
          else
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 2),
              child: Wrap(
                spacing: 7,
                runSpacing: 4,
                children: [
                  for (final preset in presets)
                    InputChip(
                      label: Text(preset.name),
                      onPressed: () => onApply(preset),
                      onDeleted: () => onDelete(preset),
                      deleteButtonTooltipMessage: 'Delete preset ${preset.name}',
                      visualDensity: VisualDensity.compact,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _OptionsCard extends StatelessWidget {
  const _OptionsCard({
    required this.detected,
    required this.target,
    required this.plan,
    required this.settings,
    required this.onChanged,
    required this.onLosslessChanged,
  });

  final DetectedFile detected;
  final PlanTarget target;
  final PlanResult plan;
  final ConvertSettings settings;
  final ValueChanged<ConvertSettings> onChanged;
  final ValueChanged<bool> onLosslessChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final format = target.outputFormat;
    final isLossyImage = (['jpg', 'webp', 'avif'].contains(format) || (format == 'pdf' && detected.category == 'image')) &&
        !(settings.lossless ?? false);
    final showLossless = format == 'webp' || (detected.category == 'image' && format == 'png');
    final showPdfOptions = plan.engine == 'webview' && format == 'pdf';
    final showResize = detected.category == 'image' &&
        FormatCatalog.imageResizeFormats.contains(format) &&
        (format != 'webp' || (settings.lossless ?? false));
    final showBitrate = FormatCatalog.audioBitrateFormats.contains(format) &&
        (detected.category == 'audio' || detected.category == 'video');
    final showVideoSize = detected.category == 'video' && FormatCatalog.videoResizeFormats.contains(format);
    final showCompression = detected.category == 'archive' && (format == 'zip' || format == 'tgz');
    final children = <Widget>[];

    if (isLossyImage) {
      final quality = settings.quality ?? 88;
      children.add(_OptionHeading(label: 'Quality', value: '$quality%'));
      children.add(Slider(
        value: quality.toDouble(),
        min: 40,
        max: 100,
        divisions: 12,
        label: '$quality%',
        onChanged: (value) => onChanged(settings.copyWith(quality: value.round())),
      ));
      children.add(Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text('Higher quality keeps more detail and makes a larger file.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
      ));
    }
    if (showLossless) {
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(Material(
        color: Colors.transparent,
        child: SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text('Lossless', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
          subtitle: Text(
            format == 'webp'
                ? 'Keep every pixel exact. Output is larger and lossy quality is ignored.'
                : 'PNG output is always lossless.',
            style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
          ),
          value: settings.lossless ?? false,
          onChanged: format == 'png' && detected.format == 'png' ? null : onLosslessChanged,
        ),
      ));
    }
    if (showResize) {
      final edge = (settings.maxWidth != null && settings.maxWidth == settings.maxHeight) ? settings.maxWidth : null;
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(_OptionHeading(label: 'Long edge', value: edge == null ? 'Original' : '$edge px'));
      children.add(const SizedBox(height: 8));
      children.add(_OptionChips<int?>(
        items: const [null, 2048, 1280, 800],
        selected: edge,
        labelFor: (value) => value == null ? 'Original' : '${value}px',
        onChanged: (value) => onChanged(
          value == null
              ? settings.copyWith(clearMaxWidth: true, clearMaxHeight: true)
              : settings.copyWith(maxWidth: value, maxHeight: value),
        ),
      ));
    }
    if (showBitrate) {
      final current = settings.bitrateKbps;
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(_OptionHeading(label: 'Bitrate', value: current == null ? 'Auto' : '$current kbps'));
      children.add(const SizedBox(height: 8));
      children.add(_OptionChips<int?>(
        items: const [null, 96, 128, 192, 256, 320],
        selected: current,
        labelFor: (value) => value == null ? 'Auto' : '$value kbps',
        onChanged: (value) => onChanged(value == null ? settings.copyWith(clearBitrate: true) : settings.copyWith(bitrateKbps: value)),
      ));
    }
    if (showVideoSize) {
      final current = settings.width == null || settings.height == null ? null : '${settings.width}x${settings.height}';
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(_OptionHeading(label: 'Resolution', value: current == null ? 'Original' : _resolutionLabel(current)));
      children.add(const SizedBox(height: 8));
      children.add(_OptionChips<String?>(
        items: const [null, '1920x1080', '1280x720', '854x480'],
        selected: current,
        labelFor: (value) => value == null ? 'Original' : _resolutionLabel(value),
        onChanged: (value) {
          if (value == null) {
            onChanged(settings.copyWith(clearWidth: true, clearHeight: true));
            return;
          }
          final parts = value.split('x');
          onChanged(settings.copyWith(width: int.parse(parts[0]), height: int.parse(parts[1])));
        },
      ));
    }
    if (showCompression) {
      final current = settings.compressionLevel ?? 6;
      final bucket = current <= 3 ? 1 : (current >= 8 ? 9 : 6);
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(_OptionHeading(label: 'Compression', value: bucket == 1 ? 'Fast' : (bucket == 9 ? 'Smaller' : 'Balanced')));
      children.add(const SizedBox(height: 8));
      children.add(_OptionChips<int>(
        items: const [1, 6, 9],
        selected: bucket,
        labelFor: (value) => value == 1 ? 'Fast' : (value == 9 ? 'Smaller' : 'Balanced'),
        onChanged: (value) => onChanged(settings.copyWith(compressionLevel: value)),
      ));
    }
    if (showPdfOptions) {
      if (children.isNotEmpty) children.add(const Divider(height: 20));
      children.add(Text('PDF page setup', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)));
      children.add(const SizedBox(height: 8));
      children.add(Row(
        children: [
          Expanded(
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'a4', label: Text('A4')),
                ButtonSegment(value: 'letter', label: Text('Letter')),
              ],
              selected: {settings.pageSize ?? 'a4'},
              onSelectionChanged: (value) => onChanged(settings.copyWith(pageSize: value.first)),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
            ),
          ),
        ],
      ));
      children.add(const SizedBox(height: 8));
      children.add(Row(
        children: [
          Expanded(
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'portrait', label: Text('Portrait')),
                ButtonSegment(value: 'landscape', label: Text('Landscape')),
              ],
              selected: {settings.orientation ?? 'portrait'},
              onSelectionChanged: (value) => onChanged(settings.copyWith(orientation: value.first)),
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
            ),
          ),
        ],
      ));
    }
    if (children.isEmpty) {
      children.add(Text('This conversion uses Henka\'s recommended settings.', style: theme.textTheme.bodySmall));
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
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
              Text('Options', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, fontSize: 15)),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  static String _resolutionLabel(String value) {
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
}

class _OptionHeading extends StatelessWidget {
  const _OptionHeading({required this.label, required this.value});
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

class _OptionChips<T> extends StatelessWidget {
  const _OptionChips({required this.items, required this.selected, required this.labelFor, required this.onChanged});
  final List<T> items;
  final T selected;
  final String Function(T value) labelFor;
  final ValueChanged<T> onChanged;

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
            onSelected: (_) => onChanged(item),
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

class _OnlineCard extends StatelessWidget {
  const _OnlineCard({required this.possible, required this.online, required this.hostLabel, required this.onChanged});
  final bool possible;
  final bool online;
  final String hostLabel;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
      decoration: BoxDecoration(
        color: (online ? scheme.secondary : scheme.surfaceContainerHighest).withValues(alpha: online ? 0.10 : 0.55),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: online ? scheme.secondary.withValues(alpha: 0.35) : scheme.outlineVariant),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Icon(Icons.cloud_outlined, size: 21, color: online ? scheme.secondary : scheme.onSurfaceVariant),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Process online', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                    Text(possible ? 'Upload to $hostLabel over HTTPS' : 'Not available for this target or settings', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                  ],
                ),
              ),
              Switch(value: online && possible, onChanged: possible ? onChanged : null),
            ],
          ),
          if (online && possible)
            Padding(
              padding: const EdgeInsets.only(left: 31, right: 6, bottom: 4),
              child: Text(
                'You will see exactly which file leaves this phone and where it goes before anything is uploaded.',
                style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
              ),
            ),
        ],
      ),
    );
  }
}

class _NotesList extends StatelessWidget {
  const _NotesList({required this.title, required this.notes});
  final String title;
  final List<String> notes;

  @override
  Widget build(BuildContext context) {
    final unique = notes.where((n) => n.trim().isNotEmpty).toSet().toList();
    if (unique.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: scheme.primaryContainer.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 13)),
          const SizedBox(height: 8),
          ...unique.map((note) => Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 5),
                      child: Container(width: 4, height: 4, decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle)),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(note, style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface, height: 1.38))),
                  ],
                ),
              )),
        ],
      ),
    );
  }
}
