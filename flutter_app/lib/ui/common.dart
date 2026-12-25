import 'package:material_ui/material_ui.dart';

import '../core/online_client.dart';
import '../models.dart';
import '../state/app_controller.dart';
import '../theme/henka_theme.dart';

/// Makes the [AppController] available to the tree without rebuilding every dependent
/// widget on each notification. Widgets that show changing state use [HenkaWatch] (with a
/// narrow selector) or a [ListenableBuilder] for the specific part they render.
class HenkaScope extends InheritedWidget {
  const HenkaScope({super.key, required this.controller, required super.child});

  final AppController controller;

  static AppController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<HenkaScope>();
    assert(scope != null, 'HenkaScope is missing above this widget.');
    return scope!.controller;
  }

  static AppController read(BuildContext context) {
    final scope = context.getInheritedWidgetOfExactType<HenkaScope>();
    assert(scope != null, 'HenkaScope is missing above this widget.');
    return scope!.controller;
  }

  @override
  bool updateShouldNotify(HenkaScope oldWidget) => !identical(controller, oldWidget.controller);
}

/// Rebuilds only when [selector] returns a different value after a controller notification.
///
/// Use immutable, value-comparable selectors (strings, numbers, booleans) so progress ticks
/// that do not affect a screen never rebuild it. Set [enabled] to false for offstage tabs so
/// they stop listening until they become visible again.
class HenkaWatch<T> extends StatefulWidget {
  const HenkaWatch({
    super.key,
    required this.selector,
    required this.builder,
    this.enabled = true,
  });

  final T Function(AppController controller) selector;
  final Widget Function(BuildContext context, AppController controller, T value) builder;
  final bool enabled;

  @override
  State<HenkaWatch<T>> createState() => _HenkaWatchState<T>();
}

class _HenkaWatchState<T> extends State<HenkaWatch<T>> {
  AppController? _controller;
  T? _value;
  bool _listening = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = HenkaScope.read(context);
    if (!identical(controller, _controller)) {
      _detach();
      _controller = controller;
      _value = widget.selector(controller);
    }
    _syncListening();
  }

  @override
  void didUpdateWidget(covariant HenkaWatch<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final controller = _controller;
    if (controller != null) _value = widget.selector(controller);
    _syncListening();
  }

  void _syncListening() {
    final controller = _controller;
    if (controller == null) return;
    final shouldListen = widget.enabled;
    if (shouldListen && !_listening) {
      controller.addListener(_onControllerChanged);
      _listening = true;
    } else if (!shouldListen && _listening) {
      controller.removeListener(_onControllerChanged);
      _listening = false;
    }
  }

  void _detach() {
    if (_listening) {
      _controller?.removeListener(_onControllerChanged);
      _listening = false;
    }
  }

  void _onControllerChanged() {
    final controller = _controller;
    if (controller == null) return;
    final next = widget.selector(controller);
    if (next != _value) {
      _value = next;
      if (mounted) setState(() {});
    }
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller!, _value as T);
}

/// Henka's own mark: two opposing arrows inside a rounded tile (no CJK glyphs).
class HenkaMark extends StatelessWidget {
  const HenkaMark({
    super.key,
    this.size = 42,
    this.background,
    this.foreground,
    this.accent,
    this.radius,
  });

  final double size;
  final Color? background;
  final Color? foreground;
  final Color? accent;
  final double? radius;

  @override
  Widget build(BuildContext context) {
    // Brand colours match the launcher icon in both light and dark themes.
    final bg = background ?? HenkaColors.iconBackground;
    final fg = foreground ?? HenkaColors.iconForeground;
    final accentColor = accent ?? HenkaColors.iconAccent;
    final corner = radius ?? size * 0.3;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(corner),
        border: Border.all(color: fg.withValues(alpha: 0.08), width: 1),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          Icon(Icons.swap_horiz_rounded, color: fg, size: size * 0.58),
          Positioned(
            right: size * 0.14,
            top: size * 0.14,
            child: Container(
              width: size * 0.17,
              height: size * 0.17,
              decoration: BoxDecoration(color: accentColor, shape: BoxShape.circle),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared bordered surface used by the redesigned cards across screens.
class HenkaCard extends StatelessWidget {
  const HenkaCard({super.key, required this.child, this.padding = const EdgeInsets.all(16), this.onTap, this.radius = 24, this.color, this.border});
  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final double radius;
  final Color? color;
  final Color? border;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
      side: BorderSide(color: border ?? scheme.outlineVariant),
    );
    return Material(
      color: color ?? theme.cardTheme.color ?? scheme.surface,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: Padding(padding: padding, child: child)),
    );
  }
}

class SectionHeader extends StatelessWidget {
  const SectionHeader({super.key, required this.title, this.trailing});
  final String title;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: theme.textTheme.titleMedium?.copyWith(fontSize: 19, fontWeight: FontWeight.w900, letterSpacing: -0.5)),
        ),
        if (trailing != null) ...[
          const SizedBox(width: 10),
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

void showSnack(BuildContext context, String message) {
  if (message.trim().isEmpty) return;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

Future<bool> confirmAction(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  bool destructive = false,
}) async {
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error) : null,
          onPressed: () => Navigator.of(ctx).pop(true),
          child: Text(confirmLabel),
        ),
      ],
    ),
  );
  return result == true;
}

IconData iconForFormat(String format, {String? category}) {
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
      return Icons.image_outlined;
    case 'pdf':
      return Icons.picture_as_pdf_outlined;
    case 'md':
    case 'txt':
    case 'html':
    case 'docx':
    case 'doc':
    case 'rtf':
    case 'odt':
    case 'epub':
      return Icons.description_outlined;
    case 'xlsx':
    case 'xls':
    case 'csv':
    case 'tsv':
      return Icons.table_chart_outlined;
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
      return Icons.graphic_eq_rounded;
    case 'mp4':
    case 'mkv':
    case 'mov':
    case 'avi':
    case 'webm':
    case 'wmv':
    case 'flv':
    case '3gp':
      return Icons.movie_outlined;
    case 'zip':
    case '7z':
    case 'tar':
    case 'gz':
    case 'tgz':
    case 'extract':
      return Icons.folder_zip_outlined;
    default:
      return iconForCategory(category ?? 'unsupported');
  }
}

IconData iconForCategory(String category) {
  switch (category) {
    case 'image':
      return Icons.photo_library_outlined;
    case 'document':
      return Icons.article_outlined;
    case 'audio':
      return Icons.audiotrack_rounded;
    case 'video':
      return Icons.videocam_outlined;
    case 'archive':
      return Icons.folder_zip_outlined;
    default:
      return Icons.insert_drive_file_outlined;
  }
}

Color accentForCategory(String category, ColorScheme scheme) {
  final dark = scheme.brightness == Brightness.dark;
  switch (category) {
    case 'image':
      return dark ? const Color(0xFF8ED6C1) : const Color(0xFF145C4B);
    case 'document':
      return dark ? const Color(0xFF9FC5FF) : const Color(0xFF2B5EA8);
    case 'audio':
      return dark ? const Color(0xFFFFC07A) : const Color(0xFFA85416);
    case 'video':
      return dark ? const Color(0xFFFFA8A1) : const Color(0xFFB33A32);
    case 'archive':
      return dark ? const Color(0xFFD3B6FF) : const Color(0xFF6A3FA8);
    default:
      return scheme.onSurfaceVariant;
  }
}

class FormatTile extends StatelessWidget {
  const FormatTile({super.key, required this.format, this.category, this.size = 44, this.highlight = false});
  final String format;
  final String? category;
  final double size;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final color = highlight ? scheme.secondary : accentForCategory(category ?? _categoryFor(format), scheme);
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.13),
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      alignment: Alignment.center,
      child: Icon(iconForFormat(format, category: category), color: color, size: size * 0.52),
    );
  }

  static String _categoryFor(String format) {
    if (['jpg', 'png', 'webp', 'bmp', 'gif', 'tiff', 'ico', 'heic', 'avif'].contains(format)) return 'image';
    if (['mp3', 'wav', 'flac', 'aac', 'm4a', 'ogg', 'opus', 'wma', 'aiff', 'alac'].contains(format)) return 'audio';
    if (['mp4', 'mkv', 'mov', 'avi', 'webm', 'wmv', 'flv', '3gp'].contains(format)) return 'video';
    if (['zip', '7z', 'tar', 'gz', 'tgz', 'extract'].contains(format)) return 'archive';
    if (['pdf', 'md', 'txt', 'html', 'xlsx', 'xls', 'csv', 'tsv'].contains(format)) return 'document';
    return 'unsupported';
  }
}

class StatusPill extends StatelessWidget {
  const StatusPill({super.key, required this.status, this.label});
  final String status;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    Color color;
    switch (status) {
      case JobStatus.done:
        color = dark ? const Color(0xFF7ED9AA) : HenkaColors.success;
      case JobStatus.failed:
        color = scheme.error;
      case JobStatus.cancelled:
        color = scheme.onSurfaceVariant;
      case JobStatus.running:
        color = scheme.primary;
      default:
        color = dark ? const Color(0xFFE3B872) : HenkaColors.warning;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.13), borderRadius: BorderRadius.circular(999)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 6, height: 6, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
          const SizedBox(width: 6),
          Text(label ?? statusLabel(status), style: TextStyle(color: color, fontWeight: FontWeight.w700, fontSize: 12)),
        ],
      ),
    );
  }
}

class InfoBanner extends StatelessWidget {
  const InfoBanner({super.key, required this.icon, required this.text, this.color});
  final IconData icon;
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tone = color ?? scheme.primary;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 13),
      decoration: BoxDecoration(
        color: tone.withValues(alpha: 0.085),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tone.withValues(alpha: 0.16)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: Icon(icon, size: 18, color: tone),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurface, height: 1.42, fontSize: 12))),
        ],
      ),
    );
  }
}

class EmptyState extends StatelessWidget {
  const EmptyState({super.key, required this.icon, required this.title, required this.message, this.action});
  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 36),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 92,
              height: 92,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [scheme.secondaryContainer, scheme.surfaceContainerHighest],
                ),
              ),
              alignment: Alignment.center,
              child: Container(
                width: 66,
                height: 66,
                decoration: BoxDecoration(color: scheme.surface, shape: BoxShape.circle, border: Border.all(color: scheme.outlineVariant)),
                child: Icon(icon, size: 30, color: scheme.onSurface),
              ),
            ),
            const SizedBox(height: 22),
            Text(title, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontSize: 21), textAlign: TextAlign.center),
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 340),
              child: Text(message, style: Theme.of(context).textTheme.bodyMedium?.copyWith(fontSize: 13.5), textAlign: TextAlign.center),
            ),
            if (action != null) ...[const SizedBox(height: 22), action!],
          ],
        ),
      ),
    );
  }
}

/// Shows the explicit per-job upload disclosure. Returns true only when the user confirms.
Future<bool> showOnlineConsentDialog(
  BuildContext context, {
  required List<String> fileNames,
  required String endpoint,
  required String outputSummary,
  bool allowInsecureLoopback = false,
}) async {
  final uri = parseOnlineEndpoint(endpoint, allowInsecureLoopback: allowInsecureLoopback);
  final host = uri == null ? 'the configured server' : endpointHostLabel(uri);
  final count = fileNames.length;
  final nameLine = count == 1 ? '"${fileNames.first}"' : '$count files (${fileNames.take(3).join(', ')}${count > 3 ? '…' : ''})';
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) {
      final scheme = Theme.of(ctx).colorScheme;
      return AlertDialog(
        icon: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(color: scheme.secondaryContainer, shape: BoxShape.circle),
          child: Icon(Icons.cloud_upload_outlined, color: scheme.onSecondaryContainer, size: 28),
        ),
        title: const Text('Upload to convert online?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('$nameLine will leave this phone and be uploaded to $host for $outputSummary.'),
              const SizedBox(height: 14),
              _consentPoint(ctx, Icons.delete_sweep_outlined, 'The uploaded copy is processed in a temporary workspace and deleted before the server sends the result back. The converted file returns to this phone over HTTPS.'),
              _consentPoint(ctx, Icons.lock_outline, 'Some formats can only be converted on this phone. Passwords, encrypted archives and archive extraction never leave it.'),
              _consentPoint(ctx, Icons.history_toggle_off, 'Henka keeps no copy on the server. If you cancel, the connection is closed and the temporary upload is discarded.'),
              const SizedBox(height: 8),
              Text('Only continue if you trust the operator of $host with this file.', style: Theme.of(ctx).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600, color: scheme.onSurface)),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.cloud_upload_rounded, size: 18),
            label: const Text('Upload & convert'),
          ),
        ],
      );
    },
  );
  return result == true;
}

Widget _consentPoint(BuildContext context, IconData icon, String text) {
  final scheme = Theme.of(context).colorScheme;
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 17, color: scheme.primary),
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(height: 1.4))),
      ],
    ),
  );
}

/// Small helper for showing the result of save/share/open actions from the queue or history.
Future<void> handleJobAction(BuildContext context, Future<JobActionResult> action) async {
  final result = await action;
  if (!context.mounted) return;
  if (result.cancelled) return;
  showSnack(context, result.message);
}

class RecipientChips extends StatelessWidget {
  const RecipientChips({super.key, required this.items, required this.selected, required this.onChanged, this.enabled = true, this.labelFor});
  final List<String> items;
  final String selected;
  final ValueChanged<String> onChanged;
  final bool enabled;
  final String Function(String)? labelFor;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: items.map((item) {
        final active = item == selected;
        final scheme = Theme.of(context).colorScheme;
        return ChoiceChip(
          label: Text(labelFor?.call(item) ?? FormatCatalog.label(item)),
          selected: active,
          onSelected: enabled ? (_) => onChanged(item) : null,
          selectedColor: scheme.primaryContainer,
          labelStyle: TextStyle(color: active ? scheme.onPrimaryContainer : scheme.onSurface, fontWeight: FontWeight.w700, fontSize: 12.5),
          side: BorderSide(color: active ? scheme.secondary.withValues(alpha: 0.45) : scheme.outlineVariant),
          showCheckmark: false,
          avatar: active ? Icon(Icons.check_rounded, size: 16, color: scheme.onPrimaryContainer) : null,
        );
      }).toList(),
    );
  }
}
