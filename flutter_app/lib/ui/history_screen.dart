import 'package:material_ui/material_ui.dart';

import '../models.dart';
import '../state/app_controller.dart';
import '../theme/henka_theme.dart';
import 'common.dart';

String _historySignature(AppController c) {
  final b = StringBuffer();
  for (final record in c.history) {
    b
      ..write('|')
      ..write(record.id)
      ..write(record.status)
      ..write(record.outputPath)
      ..write(record.savedUri)
      ..write(record.savedName)
      ..write(record.outputName)
      ..write(record.outputBytes)
      ..write(record.errorCode);
  }
  return b.toString();
}

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key, this.embedded = false, this.active = true});
  final bool embedded;
  final bool active;

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String _filter = 'all';
  String _sort = 'newest';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _clearAll(BuildContext context) async {
    final controller = HenkaScope.read(context);
    final confirmed = await confirmAction(
      context,
      title: 'Clear all history?',
      message: 'This removes every history entry and deletes Henka\'s temporary copies of those outputs from the private cache. Files you already saved to your own folders are not touched.',
      confirmLabel: 'Clear history',
      destructive: true,
    );
    if (confirmed) await controller.clearHistory();
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      enabled: widget.active,
      selector: _historySignature,
      builder: (context, controller, _) {
        return _HistoryBody(
          controller: controller,
          onClearAll: _clearAll,
          searchController: _searchController,
          query: _query,
          filter: _filter,
          sort: _sort,
          onQueryChanged: (value) => setState(() => _query = value),
          onFilterChanged: (value) => setState(() => _filter = value),
          onSortChanged: (value) => setState(() => _sort = value),
          onResetFilters: () {
            _searchController.clear();
            setState(() {
              _query = '';
              _filter = 'all';
              _sort = 'newest';
            });
          },
        );
      },
    );
  }
}

class _HistoryBody extends StatelessWidget {
  const _HistoryBody({
    required this.controller,
    required this.onClearAll,
    required this.searchController,
    required this.query,
    required this.filter,
    required this.sort,
    required this.onQueryChanged,
    required this.onFilterChanged,
    required this.onSortChanged,
    required this.onResetFilters,
  });

  final AppController controller;
  final Future<void> Function(BuildContext context) onClearAll;
  final TextEditingController searchController;
  final String query;
  final String filter;
  final String sort;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<String> onFilterChanged;
  final ValueChanged<String> onSortChanged;
  final VoidCallback onResetFilters;

  List<HistoryRecord> _filtered(List<HistoryRecord> all) {
    final needle = query.trim().toLowerCase();
    final out = all.where((record) {
      if (filter == 'done' && record.status != JobStatus.done) return false;
      if (filter == 'failed' && record.status != JobStatus.failed) return false;
      if (filter == 'saved' && record.savedUri == null) return false;
      if (needle.isEmpty) return true;
      final haystack = '${record.inputName} ${record.outputName} ${record.inputLabel} ${record.outputLabel} ${record.outputFormat} ${record.errorCode ?? ''}'.toLowerCase();
      return haystack.contains(needle);
    }).toList();
    switch (sort) {
      case 'oldest':
        out.sort((a, b) => a.finishedAt.compareTo(b.finishedAt));
      case 'largest':
        out.sort((a, b) => b.outputBytes.compareTo(a.outputBytes));
      default:
        out.sort((a, b) => b.finishedAt.compareTo(a.finishedAt));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final history = controller.history;
    final visible = _filtered(history);
    final doneCount = history.where((r) => r.status == JobStatus.done).length;
    final failedCount = history.where((r) => r.status == JobStatus.failed).length;
    final savedCount = history.where((r) => r.savedUri != null).length;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('History'),
            Text(history.isEmpty ? 'No conversions yet' : '${history.length} record${history.length == 1 ? '' : 's'}', style: theme.textTheme.bodySmall?.copyWith(fontSize: 12)),
          ],
        ),
        actions: [
          if (history.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(onPressed: () => onClearAll(context), child: const Text('Clear all')),
            ),
        ],
      ),
      body: history.isEmpty
          ? const EmptyState(
              icon: Icons.history_rounded,
              title: 'No history yet',
              message: 'Finished conversions appear here with their output size, validation and any notes. Save the ones you want to keep.',
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              children: [
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: searchController,
                        onChanged: onQueryChanged,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          hintText: 'Search history',
                          prefixIcon: const Icon(Icons.search_rounded, size: 20),
                          suffixIcon: query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: 'Clear search',
                                  icon: const Icon(Icons.close_rounded, size: 18),
                                  onPressed: () {
                                    searchController.clear();
                                    onQueryChanged('');
                                  },
                                ),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    PopupMenuButton<String>(
                      tooltip: 'Sort history',
                      initialValue: sort,
                      onSelected: onSortChanged,
                      itemBuilder: (context) => const [
                        PopupMenuItem(value: 'newest', child: Text('Newest first')),
                        PopupMenuItem(value: 'oldest', child: Text('Oldest first')),
                        PopupMenuItem(value: 'largest', child: Text('Largest output')),
                      ],
                      icon: Icon(
                        sort == 'largest' ? Icons.sort_rounded : Icons.swap_vert_rounded,
                        color: scheme.onSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _FilterChipX(label: 'All', selected: filter == 'all', onTap: () => onFilterChanged('all')),
                      const SizedBox(width: 6),
                      _FilterChipX(label: 'Completed', selected: filter == 'done', onTap: () => onFilterChanged('done')),
                      const SizedBox(width: 6),
                      _FilterChipX(label: 'Failed', selected: filter == 'failed', onTap: () => onFilterChanged('failed')),
                      const SizedBox(width: 6),
                      _FilterChipX(label: 'Saved only', selected: filter == 'saved', onTap: () => onFilterChanged('saved')),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 7,
                  runSpacing: 6,
                  children: [
                    _MetricChip(label: '$doneCount done'),
                    _MetricChip(label: '$savedCount saved'),
                    _MetricChip(label: '$failedCount failed'),
                    _MetricChip(label: sort == 'oldest' ? 'Oldest first' : (sort == 'largest' ? 'Largest output' : 'Newest first')),
                  ],
                ),
                const SizedBox(height: 12),
                if (visible.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: EmptyState(
                      icon: Icons.search_off_rounded,
                      title: 'No matching conversions',
                      message: 'Try a different name or clear the filters.',
                      action: OutlinedButton.icon(
                        onPressed: onResetFilters,
                        icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                        label: const Text('Clear filters'),
                      ),
                    ),
                  )
                else
                  ...visible.map((record) => Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: _HistoryCard(
                          record: record,
                          onSave: () => handleJobAction(context, controller.saveJob(record.id)),
                          onShare: () => handleJobAction(context, controller.shareJob(record.id)),
                          onOpen: () => handleJobAction(context, controller.openJob(record.id)),
                          onRemove: () {
                            controller.feedback('tap');
                            controller.removeHistory(record.id);
                          },
                        ),
                      )),
              ],
            ),
    );
  }
}

class _FilterChipX extends StatelessWidget {
  const _FilterChipX({required this.label, required this.selected, required this.onTap});
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ChoiceChip(
      label: Text(label),
      selected: selected,
      onSelected: (_) => onTap(),
      showCheckmark: false,
      visualDensity: VisualDensity.compact,
      selectedColor: scheme.primaryContainer,
      labelStyle: TextStyle(
        color: selected ? scheme.onPrimaryContainer : scheme.onSurface,
        fontWeight: FontWeight.w700,
        fontSize: 12,
      ),
      side: BorderSide(color: selected ? scheme.secondary.withValues(alpha: 0.45) : scheme.outlineVariant),
    );
  }
}

class _MetricChip extends StatelessWidget {
  const _MetricChip({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: scheme.surfaceContainerHigh, borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: 10.8, fontWeight: FontWeight.w700, color: scheme.onSurfaceVariant)),
    );
  }
}

class _HistoryCard extends StatelessWidget {
  const _HistoryCard({
    required this.record,
    required this.onSave,
    required this.onShare,
    required this.onOpen,
    required this.onRemove,
  });

  final HistoryRecord record;
  final VoidCallback onSave;
  final VoidCallback onShare;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final done = record.status == JobStatus.done;
    final hasOutput = done && record.outputPath != null && record.outputPath!.isNotEmpty;
    final failed = record.status == JobStatus.failed;
    final targetLabel = record.isExtract ? 'extract' : record.outputFormat;
    final inputCategory = record.category;
    final sizeChange = done ? FormatCatalog.sizeChangeLabel(record.inputBytes, record.outputBytes) : null;
    final explanation = failed ? explainJobError(record.errorCode, record.errorMessage) : null;

    return Container(
      padding: const EdgeInsets.all(15),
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
              FormatTile(format: record.inputFormat, category: inputCategory, size: 40),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: Icon(Icons.arrow_forward_rounded, size: 16, color: scheme.onSurfaceVariant),
              ),
              FormatTile(format: targetLabel, category: inputCategory, size: 40, highlight: true),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(record.outputName, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 14)),
                    const SizedBox(height: 2),
                    Text('${record.inputName} · ${record.inputLabel}${record.inputBytes > 0 ? ' (${FormatCatalog.formatBytes(record.inputBytes)})' : ''} → ${record.outputLabel}', maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.3)),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(status: record.status),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 7,
            runSpacing: 5,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(FormatCatalog.formatDate(record.finishedAt), style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.2)),
              if (done) Text('· ${FormatCatalog.formatBytes(record.outputBytes)}', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.2)),
              if (sizeChange != null) _HistoryChip(label: sizeChange, success: true),
              if (record.engine != null) _HistoryChip(label: engineLabel(record.engine)),
              if (record.savedUri != null) const _HistoryChip(label: 'Saved'),
            ],
          ),
          if (done && record.validation != null && record.validation!.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.32), borderRadius: BorderRadius.circular(13)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.verified_rounded, size: 16, color: scheme.primary),
                  const SizedBox(width: 7),
                  Expanded(child: Text(record.validation!, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.6, color: scheme.onSurface, height: 1.35))),
                ],
              ),
            ),
          ],
          if (failed) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(13)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded, size: 16, color: scheme.error),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(explanation!.title, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 12.2, color: scheme.onSurface)),
                        const SizedBox(height: 2),
                        Text(
                          '${record.errorMessage ?? 'Conversion failed.'}${record.errorCode != null ? ' (${record.errorCode})' : ''}',
                          style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.6, color: scheme.onSurface, height: 1.35),
                        ),
                        const SizedBox(height: 3),
                        Text(explanation.hint, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.4, height: 1.35)),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (record.warnings.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...record.warnings.take(3).map((warning) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Icon(Icons.circle, size: 4.5, color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(width: 7),
                      Expanded(child: Text(warning, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.2))),
                    ],
                  ),
                )),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              if (hasOutput) ...[
                Expanded(
                  child: Wrap(
                    spacing: 7,
                    runSpacing: 6,
                    children: [
                      FilledButton.icon(
                        onPressed: onSave,
                        icon: const Icon(Icons.save_alt_rounded, size: 16),
                        label: Text(record.isExtract ? 'Save folder' : 'Save'),
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 12), visualDensity: VisualDensity.compact),
                      ),
                      if (!record.isExtract)
                        OutlinedButton.icon(
                          onPressed: onShare,
                          icon: const Icon(Icons.ios_share_rounded, size: 16),
                          label: const Text('Share'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 11), visualDensity: VisualDensity.compact),
                        ),
                      if (!record.isExtract)
                        OutlinedButton.icon(
                          onPressed: onOpen,
                          icon: const Icon(Icons.open_in_new_rounded, size: 16),
                          label: const Text('Open'),
                          style: OutlinedButton.styleFrom(minimumSize: const Size(0, 40), padding: const EdgeInsets.symmetric(horizontal: 11), visualDensity: VisualDensity.compact),
                        ),
                    ],
                  ),
                ),
              ] else
                Expanded(
                  child: Text(
                    done
                        ? 'Temporary output was cleared. Convert again to save or share it.'
                        : (record.status == JobStatus.cancelled
                            ? 'Cancelled by you · nothing was saved.'
                            : 'Nothing was saved. Convert again from Home if needed.'),
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                  ),
                ),
              IconButton(
                tooltip: 'Delete from history',
                onPressed: onRemove,
                icon: Icon(Icons.delete_outline_rounded, size: 20, color: scheme.onSurfaceVariant),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _HistoryChip extends StatelessWidget {
  const _HistoryChip({required this.label, this.success = false});
  final String label;
  final bool success;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = success ? (Theme.of(context).brightness == Brightness.dark ? const Color(0xFF7ED9AA) : HenkaColors.success) : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(999)),
      child: Text(label, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: color)),
    );
  }
}
