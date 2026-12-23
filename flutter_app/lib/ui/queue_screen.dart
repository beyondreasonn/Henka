import 'package:material_ui/material_ui.dart';

import '../core/online_client.dart';
import '../models.dart';
import '../state/app_controller.dart';
import '../theme/henka_theme.dart';
import 'common.dart';

String _queueSignature(AppController c) {
  final b = StringBuffer()
    ..write(c.queuePaused ? '1' : '0')
    ..write('|')
    ..write(c.activeJobId ?? '');
  for (final job in c.queue) {
    b
      ..write('|')
      ..write(job.id)
      ..write(job.status)
      ..write(job.progress)
      ..write(job.stage)
      ..write(job.outputBytes)
      ..write(job.savedUri)
      ..write(job.savedName)
      ..write(job.errorCode)
      ..write(job.errorMessage)
      ..write(job.validation)
      ..write(job.outputPath)
      ..write(job.warnings.length)
      ..write(job.settings.quality);
  }
  return b.toString();
}

class QueueScreen extends StatelessWidget {
  const QueueScreen({super.key, required this.onConvertAnother, this.embedded = false, this.active = true});
  final VoidCallback onConvertAnother;
  final bool embedded;
  final bool active;

  Future<void> _retry(BuildContext context, ConvertJob job) async {
    final controller = HenkaScope.read(context);
    if (job.online) {
      if (!controller.settings.onlineEnabled || parseOnlineEndpoint(controller.settings.onlineEndpoint, allowInsecureLoopback: controller.allowInsecureLoopback) == null) {
        showSnack(context, 'Online processing is turned off or not configured. Turn it on in Settings, or remove this job and convert on-device.');
        return;
      }
      final consent = await showOnlineConsentDialog(
        context,
        fileNames: [job.inputName],
        endpoint: controller.settings.onlineEndpoint,
        outputSummary: '${job.inputLabel} → ${job.outputLabel}',
        allowInsecureLoopback: controller.allowInsecureLoopback,
      );
      if (!consent || !context.mounted) return;
    }
    try {
      await controller.retryJob(job.id, onlineConsentGiven: job.online);
    } on OnlineConsentException catch (e) {
      if (context.mounted) showSnack(context, e.message);
    } catch (e) {
      if (context.mounted) showSnack(context, 'Could not retry this job: $e');
    }
  }

  Future<void> _clearFinished(BuildContext context) async {
    final controller = HenkaScope.read(context);
    final confirmed = await confirmAction(
      context,
      title: 'Clear finished jobs?',
      message: 'Finished, failed and cancelled items leave the queue. Completed outputs stay available in History until you clear them.',
      confirmLabel: 'Clear finished',
    );
    if (confirmed) await controller.clearFinishedQueue();
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      enabled: active,
      selector: _queueSignature,
      builder: (context, controller, _) {
        return _QueueBody(
          controller: controller,
          embedded: embedded,
          onConvertAnother: onConvertAnother,
          onRetry: _retry,
          onClearFinished: _clearFinished,
        );
      },
    );
  }
}

class _QueueBody extends StatelessWidget {
  const _QueueBody({
    required this.controller,
    required this.embedded,
    required this.onConvertAnother,
    required this.onRetry,
    required this.onClearFinished,
  });

  final AppController controller;
  final bool embedded;
  final VoidCallback onConvertAnother;
  final Future<void> Function(BuildContext context, ConvertJob job) onRetry;
  final Future<void> Function(BuildContext context) onClearFinished;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final queue = controller.queue;
    final finished = queue.where((j) => JobStatus.isFinished(j.status)).length;
    final active = queue.where((j) => JobStatus.isActive(j.status)).length;
    final paused = controller.queuePaused;
    final queuedCount = controller.queuedCount;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Queue'),
            Text(
              paused
                  ? 'Paused${queuedCount > 0 ? ' · $queuedCount waiting' : ''}'
                  : (active > 0 ? '$active active · ${queue.length} total' : (queue.isEmpty ? 'Nothing queued' : '${queue.length} item${queue.length == 1 ? '' : 's'}')),
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
            ),
          ],
        ),
        actions: [
          if (active > 0 || paused)
            IconButton(
              tooltip: paused ? 'Resume queue' : 'Pause queue',
              onPressed: () {
                controller.feedback('tap');
                if (paused) {
                  controller.resumeQueue();
                } else {
                  controller.pauseQueue();
                }
              },
              icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
            ),
          if (finished > 0)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: TextButton(onPressed: () => onClearFinished(context), child: const Text('Clear finished')),
            ),
        ],
      ),
      body: queue.isEmpty
          ? EmptyState(
              icon: Icons.layers_outlined,
              title: 'Your queue is empty',
              message: 'Pick a file from Home and Henka will show only the conversions it can genuinely finish on this device.',
              action: FilledButton.icon(
                onPressed: onConvertAnother,
                icon: const Icon(Icons.add_rounded, size: 19),
                label: const Text('Choose a file'),
              ),
            )
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
              itemCount: queue.length + (paused ? 1 : 0),
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                if (paused && index == 0) {
                  return Container(
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                    decoration: BoxDecoration(
                      color: scheme.secondaryContainer.withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: scheme.secondary.withValues(alpha: 0.25)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.pause_circle_outline_rounded, size: 20, color: scheme.secondary),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            'Queue paused — the current job finishes, the next one waits.',
                            style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, color: scheme.onSurface),
                          ),
                        ),
                        TextButton(
                          onPressed: () {
                            controller.feedback('tap');
                            controller.resumeQueue();
                          },
                          child: const Text('Resume'),
                        ),
                      ],
                    ),
                  );
                }
                final job = queue[paused ? index - 1 : index];
                return _JobCard(
                  job: job,
                  onCancel: () {
                    controller.feedback('tap');
                    controller.cancelJob(job.id);
                  },
                  onRetry: () => onRetry(context, job),
                  onRemove: () {
                    controller.feedback('tap');
                    controller.removeQueuedJob(job.id);
                  },
                  onSave: () => handleJobAction(context, controller.saveJob(job.id)),
                  onShare: () => handleJobAction(context, controller.shareJob(job.id)),
                  onOpen: () => handleJobAction(context, controller.openJob(job.id)),
                );
              },
            ),
    );
  }
}

class _JobCard extends StatelessWidget {
  const _JobCard({
    required this.job,
    required this.onCancel,
    required this.onRetry,
    required this.onRemove,
    required this.onSave,
    required this.onShare,
    required this.onOpen,
  });

  final ConvertJob job;
  final VoidCallback onCancel;
  final VoidCallback onRetry;
  final VoidCallback onRemove;
  final VoidCallback onSave;
  final VoidCallback onShare;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isActive = JobStatus.isActive(job.status);
    final isDone = job.status == JobStatus.done;
    final isFailed = job.status == JobStatus.failed;
    final isCancelled = job.status == JobStatus.cancelled;
    final targetLabel = job.outputFormat == 'extract' ? 'extract' : job.outputFormat;
    final sizeChange = isDone ? FormatCatalog.sizeChangeLabel(job.inputBytes, job.outputBytes) : null;
    final explanation = isFailed ? explainJobError(job.errorCode, job.errorMessage) : null;

    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: theme.cardTheme.color ?? scheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: isDone ? scheme.primary.withValues(alpha: 0.32) : scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              FormatTile(format: job.inputFormat, category: job.category, size: 42),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 7),
                child: Icon(Icons.arrow_forward_rounded, size: 17, color: scheme.onSurfaceVariant),
              ),
              FormatTile(format: targetLabel, category: job.category, size: 42, highlight: true),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(job.inputName, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800, fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(
                      '${job.inputLabel}${job.inputBytes > 0 ? ' · ${FormatCatalog.formatBytes(job.inputBytes)}' : ''} → ${job.outputLabel}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              StatusPill(status: job.status),
            ],
          ),
          if (isActive) ...[
            const SizedBox(height: 14),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: job.progress <= 0 ? null : job.progress / 100,
                minHeight: 7,
                backgroundColor: scheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    job.stage,
                    style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface),
                  ),
                ),
                Text(
                  '${job.progress}%${job.online ? ' · Online' : ''}',
                  style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700, color: scheme.primary),
                ),
              ],
            ),
          ],
          if (isDone) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.35), borderRadius: BorderRadius.circular(14)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.verified_rounded, size: 17, color: scheme.primary),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      job.validation?.isNotEmpty == true ? job.validation! : 'Output verified (${FormatCatalog.formatBytes(job.outputBytes)})',
                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface, height: 1.35, fontSize: 11.8),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text('${job.outputName} · ${FormatCatalog.formatBytes(job.outputBytes)}', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5, fontWeight: FontWeight.w600, color: scheme.onSurface)),
                if (sizeChange != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2.5),
                    decoration: BoxDecoration(color: HenkaColors.success.withValues(alpha: 0.11), borderRadius: BorderRadius.circular(999)),
                    child: Text(sizeChange, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: HenkaColors.success)),
                  ),
                if (job.engine != null) Text('· ${job.online ? 'Online' : 'On device'}', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
              ],
            ),
            if (job.savedUri != null) ...[
              const SizedBox(height: 7),
              Row(
                children: [
                  Icon(Icons.check_circle_rounded, size: 15, color: scheme.primary),
                  const SizedBox(width: 5),
                  Expanded(child: Text('Saved as ${job.savedName ?? job.outputName}', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5, color: scheme.primary, fontWeight: FontWeight.w600))),
                ],
              ),
            ],
          ],
          if (isFailed) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(color: scheme.errorContainer.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(14)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.error_outline_rounded, size: 17, color: scheme.error),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(explanation!.title, style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w800, color: scheme.onSurface, fontSize: 12.5)),
                        const SizedBox(height: 3),
                        Text(job.errorMessage ?? 'Conversion failed.', style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurface, height: 1.35, fontSize: 12)),
                        const SizedBox(height: 4),
                        Text(explanation.hint, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5, height: 1.35)),
                        if (job.errorCode != null) ...[
                          const SizedBox(height: 3),
                          Text(job.errorCode!, style: theme.textTheme.bodySmall?.copyWith(fontSize: 10.5, letterSpacing: 0.4, fontWeight: FontWeight.w700, color: scheme.error)),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          if (isCancelled) ...[
            const SizedBox(height: 10),
            Text('Nothing was saved. You can retry from the original file or remove this item.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.8)),
          ],
          if (job.warnings.isNotEmpty) ...[
            const SizedBox(height: 9),
            ...job.warnings.take(3).map((warning) => Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Padding(
                        padding: const EdgeInsets.only(top: 5),
                        child: Icon(Icons.circle, size: 4.5, color: scheme.onSurfaceVariant),
                      ),
                      const SizedBox(width: 7),
                      Expanded(child: Text(warning, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.3))),
                    ],
                  ),
                )),
          ],
          const SizedBox(height: 12),
          if (isDone)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: onSave,
                  icon: const Icon(Icons.save_alt_rounded, size: 17),
                  label: Text(job.isExtract ? 'Save folder' : 'Save'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 14), visualDensity: VisualDensity.compact),
                ),
                if (!job.isExtract)
                  OutlinedButton.icon(
                    onPressed: onShare,
                    icon: const Icon(Icons.ios_share_rounded, size: 17),
                    label: const Text('Share'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 13), visualDensity: VisualDensity.compact),
                  ),
                if (!job.isExtract)
                  OutlinedButton.icon(
                    onPressed: onOpen,
                    icon: const Icon(Icons.open_in_new_rounded, size: 17),
                    label: const Text('Open'),
                    style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 13), visualDensity: VisualDensity.compact),
                  ),
                IconButton(
                  tooltip: 'Remove from queue',
                  onPressed: onRemove,
                  icon: Icon(Icons.close_rounded, size: 20, color: scheme.onSurfaceVariant),
                ),
              ],
            )
          else if (isActive)
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: onCancel,
                  icon: const Icon(Icons.stop_circle_outlined, size: 17),
                  label: Text(job.stage == 'Cancelling…' ? 'Cancelling…' : 'Cancel'),
                  style: OutlinedButton.styleFrom(minimumSize: const Size(0, 42), visualDensity: VisualDensity.compact),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    job.online ? 'Uploaded only after your confirmation' : 'Running on this device',
                    textAlign: TextAlign.end,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.3),
                  ),
                ),
              ],
            )
          else
            Row(
              children: [
                FilledButton.tonalIcon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_rounded, size: 17),
                  label: const Text('Retry'),
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 42), padding: const EdgeInsets.symmetric(horizontal: 14), visualDensity: VisualDensity.compact),
                ),
                const SizedBox(width: 8),
                TextButton.icon(
                  onPressed: onRemove,
                  icon: const Icon(Icons.delete_outline_rounded, size: 17),
                  label: const Text('Remove'),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
