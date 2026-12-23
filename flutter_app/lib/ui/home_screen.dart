import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../models.dart';
import '../state/app_controller.dart';
import '../theme/henka_theme.dart';
import 'batch_screen.dart';
import 'common.dart';
import 'convert_screen.dart';

/// Picks files with SAF, stages them into Henka's private cache and opens the single or batch
/// conversion flow. Unsupported files stay visible with an honest explanation.
Future<void> startPickFlow(
  BuildContext context, {
  required List<String> mimes,
  required VoidCallback onShowQueue,
  bool allowMultiple = true,
  String? preferredFormat,
}) async {
  final controller = HenkaScope.read(context);
  List<PickedFile> picked;
  try {
    picked = await controller.platform.pickFiles(mimes: mimes, multiple: allowMultiple);
  } on PlatformException catch (e) {
    if (context.mounted) showSnack(context, e.message ?? 'The file picker is unavailable (${e.code}).');
    return;
  } catch (e) {
    if (context.mounted) showSnack(context, 'Could not open the file picker: $e');
    return;
  }
  if (picked.isEmpty || !context.mounted) return;

  var dialogOpen = true;
  unawaited(showDialog<void>(
    context: context,
    barrierDismissible: false,
    useRootNavigator: true,
    builder: (_) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(
          children: [
            const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2.6)),
            const SizedBox(width: 18),
            Expanded(child: Text(picked.length == 1 ? 'Inspecting ${picked.first.name}…' : 'Inspecting ${picked.length} files…')),
          ],
        ),
      ),
    ),
  ));

  final inspected = <InspectedFile>[];
  final failures = <String>[];
  for (final file in picked) {
    try {
      inspected.add(await controller.inspectPicked(file));
    } on CoreException catch (e) {
      failures.add('${file.name}: ${e.message}');
    } catch (e) {
      failures.add('${file.name}: could not inspect this file.');
    }
  }

  if (context.mounted) {
    if (dialogOpen) {
      Navigator.of(context, rootNavigator: true).pop();
      dialogOpen = false;
    }
  }
  if (failures.isNotEmpty && context.mounted) {
    showSnack(context, failures.first + (failures.length > 1 ? ' (+${failures.length - 1} more)' : ''));
  }
  if (inspected.isEmpty || !context.mounted) return;

  if (inspected.length == 1) {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ConvertScreen(
        inspected: inspected.first,
        onShowQueue: onShowQueue,
        preferredFormat: preferredFormat,
      ),
    ));
  } else {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => BatchScreen(
        items: inspected,
        onShowQueue: onShowQueue,
        preferredFormat: preferredFormat,
      ),
    ));
  }
}

String _homeSignature(AppController c) => [
      c.coreVersion,
      c.coreUnavailableReason,
      c.activeCount,
      // Bumped whenever history is persisted, so saved/purged/removed records refresh Home
      // without re-serializing the recent list on every queue progress tick.
      c.historyRevision,
      c.settings.favoriteFormats.join(','),
    ].join('|');

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.onShowQueue, this.active = true});
  final VoidCallback onShowQueue;
  final bool active;

  Future<void> _pick(BuildContext context, List<String> mimes, {String? preferredFormat}) {
    final controller = HenkaScope.read(context);
    controller.feedback('tap');
    return startPickFlow(
      context,
      mimes: mimes,
      onShowQueue: onShowQueue,
      preferredFormat: preferredFormat,
    );
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      enabled: active,
      selector: _homeSignature,
      builder: (context, controller, _) {
        return _HomeBody(controller: controller, onShowQueue: onShowQueue, onPick: _pick);
      },
    );
  }
}

class _HomeBody extends StatelessWidget {
  const _HomeBody({required this.controller, required this.onShowQueue, required this.onPick});
  final AppController controller;
  final VoidCallback onShowQueue;
  final Future<void> Function(BuildContext context, List<String> mimes, {String? preferredFormat}) onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final coreReady = controller.coreVersion.isNotEmpty;
    final history = controller.history.take(3).toList();
    final pinned = controller.settings.favoriteFormats;

    return HenkaBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          bottom: false,
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 32),
                sliver: SliverList.list(
                  children: [
                    Row(
                      children: [
                        HenkaMark(size: 44, background: scheme.primary, foreground: scheme.onPrimary, accent: scheme.secondary),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('henka', style: theme.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -1.1, height: 1.0)),
                              const SizedBox(height: 3),
                              Text('Private file converter', style: theme.textTheme.bodySmall?.copyWith(letterSpacing: 0.15, fontSize: 11.5)),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                          decoration: BoxDecoration(
                            color: scheme.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: scheme.outlineVariant),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                width: 7,
                                height: 7,
                                decoration: BoxDecoration(color: coreReady ? HenkaColors.success : scheme.error, shape: BoxShape.circle),
                              ),
                              const SizedBox(width: 6),
                              Text(coreReady ? '0.1.0 · Ready' : '0.1.0 · Setup needed', style: theme.textTheme.labelMedium?.copyWith(fontSize: 11.5)),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _HeroCard(
                      coreReady: coreReady,
                      onPickAny: () => onPick(context, const ['*/*']),
                      onShowQueue: onShowQueue,
                      activeCount: controller.activeCount,
                    ),
                    const SizedBox(height: 30),
                    const SectionHeader(title: 'Convert by type', trailing: 'Supported pairs only'),
                    const SizedBox(height: 12),
                    LayoutBuilder(
                      builder: (context, constraints) {
                        final columns = constraints.maxWidth >= 700 ? 4 : (constraints.maxWidth >= 520 ? 3 : 2);
                        return GridView.builder(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          padding: EdgeInsets.zero,
                          itemCount: FormatCatalog.categories.length,
                          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                            crossAxisCount: columns,
                            mainAxisSpacing: 12,
                            crossAxisSpacing: 12,
                            mainAxisExtent: 156,
                          ),
                          itemBuilder: (context, index) {
                            final category = FormatCatalog.categories[index];
                            return _CategoryCard(
                              category: category,
                              onTap: () => onPick(context, category.pickerMimes),
                            );
                          },
                        );
                      },
                    ),
                    if (pinned.isNotEmpty) ...[
                      const SizedBox(height: 28),
                      const SectionHeader(title: 'Pinned formats', trailing: 'Tap to convert'),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final format in pinned)
                            ActionChip(
                              avatar: Icon(Icons.star_rounded, size: 17, color: scheme.secondary),
                              label: Text(FormatCatalog.label(format)),
                              tooltip: 'Pick a file and convert to ${FormatCatalog.label(format)}',
                              onPressed: () => onPick(
                                context,
                                FormatCatalog.pickerMimesForFormat(format),
                                preferredFormat: format,
                              ),
                            ),
                        ],
                      ),
                    ],
                    if (history.isNotEmpty) ...[
                      const SizedBox(height: 30),
                      SectionHeader(title: 'Recent', trailing: '${controller.history.length} in history'),
                      const SizedBox(height: 12),
                      ...history.map((record) => Padding(
                            padding: const EdgeInsets.only(bottom: 10),
                            child: _RecentTile(record: record),
                          )),
                    ],
                    const SizedBox(height: 26),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.lock_outline_rounded, size: 15, color: scheme.onSurfaceVariant),
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            'On-device by default. Files stay in a private cache and only leave it when you save, share or choose online.',
                            style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeroCard extends StatelessWidget {
  const _HeroCard({required this.coreReady, required this.onPickAny, required this.onShowQueue, required this.activeCount});
  final bool coreReady;
  final VoidCallback onPickAny;
  final VoidCallback onShowQueue;
  final int activeCount;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    return ClipRRect(
      borderRadius: BorderRadius.circular(30),
      child: Container(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(30),
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: dark
                ? const [HenkaColors.darkHeroStart, HenkaColors.darkHeroEnd]
                : const [HenkaColors.heroStart, HenkaColors.heroEnd],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.07)),
        ),
        child: Stack(
          children: [
            Positioned(
              top: -90,
              right: -70,
              child: IgnorePointer(
                child: Container(
                  width: 250,
                  height: 250,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(colors: [
                      HenkaColors.heroGlow.withValues(alpha: 0.55),
                      Colors.transparent,
                    ]),
                  ),
                ),
              ),
            ),
            Positioned(
              bottom: -110,
              left: -60,
              child: IgnorePointer(
                child: Container(
                  width: 230,
                  height: 230,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white.withValues(alpha: 0.06), width: 26),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 22),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _HeroPill(
                        label: coreReady ? 'Ready to convert' : 'Converter unavailable',
                        dot: coreReady ? const Color(0xFF8FF0C8) : const Color(0xFFFFB4AB),
                      ),
                      const _HeroPill(label: 'Private', icon: Icons.lock_rounded),
                    ],
                  ),
                  const SizedBox(height: 22),
                  Text(
                    'Convert files.\nKeep them yours.',
                    style: theme.textTheme.headlineMedium?.copyWith(color: const Color(0xFFFBF7EF), fontSize: 31, height: 1.08, fontWeight: FontWeight.w900, letterSpacing: -1.2),
                  ),
                  const SizedBox(height: 11),
                  Text(
                    'Images, documents, audio, video and archives. No account, no clutter.',
                    style: TextStyle(color: Colors.white.withValues(alpha: 0.70), height: 1.42, fontSize: 13.5, fontWeight: FontWeight.w500),
                  ),
                  const SizedBox(height: 24),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: const Color(0xFFF8F4EC),
                            foregroundColor: HenkaColors.ink,
                            minimumSize: const Size(0, 54),
                            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                          ),
                          onPressed: onPickAny,
                          icon: const Icon(Icons.add_rounded, size: 21),
                          label: const Text('Choose a file'),
                        ),
                      ),
                      const SizedBox(width: 10),
                      IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.white.withValues(alpha: 0.10),
                          foregroundColor: const Color(0xFFFBF7EF),
                          minimumSize: const Size(54, 54),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                          side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
                        ),
                        tooltip: activeCount > 0 ? 'Open queue ($activeCount active)' : 'Open queue',
                        onPressed: onShowQueue,
                        icon: Badge(
                          isLabelVisible: activeCount > 0,
                          label: Text('$activeCount'),
                          backgroundColor: HenkaColors.heroGlow,
                          textColor: Colors.white,
                          child: const Icon(Icons.tune_rounded),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _HeroPill extends StatelessWidget {
  const _HeroPill({required this.label, this.dot, this.icon});
  final String label;
  final Color? dot;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.09),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot != null) ...[
            Container(width: 6, height: 6, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 6),
          ],
          if (icon != null) ...[
            Icon(icon, size: 12.5, color: Colors.white70),
            const SizedBox(width: 4),
          ],
          Text(label, style: const TextStyle(color: Color(0xFFF7F3EB), fontSize: 11.5, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

class _CategoryCard extends StatefulWidget {
  const _CategoryCard({required this.category, required this.onTap});
  final CategoryInfo category;
  final VoidCallback onTap;

  @override
  State<_CategoryCard> createState() => _CategoryCardState();
}

class _CategoryCardState extends State<_CategoryCard> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final category = widget.category;
    final accent = accentForCategory(category.key, scheme);
    return AnimatedScale(
      scale: _pressed ? 0.965 : 1.0,
      duration: const Duration(milliseconds: 100),
      curve: Curves.easeOut,
      child: Material(
        color: theme.cardTheme.color ?? scheme.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
          side: BorderSide(color: scheme.outlineVariant),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: widget.onTap,
          onTapDown: (_) => setState(() => _pressed = true),
          onTapUp: (_) => setState(() => _pressed = false),
          onTapCancel: () => setState(() => _pressed = false),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(color: accent.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(13)),
                      child: Icon(iconForCategory(category.key), color: accent, size: 21),
                    ),
                    const Spacer(),
                    Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(color: scheme.surfaceContainerLow, shape: BoxShape.circle, border: Border.all(color: scheme.outlineVariant)),
                      child: Icon(Icons.arrow_outward_rounded, size: 14, color: scheme.onSurface),
                    ),
                  ],
                ),
                const Spacer(),
                Text(category.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w900, fontSize: 15.5, letterSpacing: -0.3)),
                const SizedBox(height: 1),
                Text(category.tagline, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.8, height: 1.25, color: accent, fontWeight: FontWeight.w800)),
                const SizedBox(height: 4),
                Text(
                  category.blurb,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 10.4, height: 1.25),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _RecentTile extends StatelessWidget {
  const _RecentTile({required this.record});
  final HistoryRecord record;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final controller = HenkaScope.read(context);
    final completable = record.status == JobStatus.done && record.outputPath != null && record.outputPath!.isNotEmpty;
    final change = completable ? FormatCatalog.sizeChangeLabel(record.inputBytes, record.outputBytes) : null;
    return HenkaCard(
      radius: 20,
      padding: const EdgeInsets.all(12),
      onTap: completable ? () => handleJobAction(context, controller.openJob(record.id)) : null,
      child: Row(
        children: [
          FormatTile(format: record.isExtract ? 'extract' : record.outputFormat, category: record.category, size: 46),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(record.outputName, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 13.5)),
                const SizedBox(height: 3),
                Text(
                  '${record.inputLabel} → ${record.outputLabel}${completable ? ' · ${FormatCatalog.formatBytes(record.outputBytes)}' : ''}${change == null ? '' : ' · $change'}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          StatusPill(status: record.status),
        ],
      ),
    );
  }
}
