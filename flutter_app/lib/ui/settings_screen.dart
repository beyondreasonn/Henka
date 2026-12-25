import 'package:material_ui/material_ui.dart';

import '../app_info.dart';
import '../core/online_client.dart';
import '../core/update_service.dart';
import '../models.dart';
import '../state/app_controller.dart';
import 'common.dart';

String _settingsSignature(AppController c) {
  final s = c.settings;
  return [
    s.onlineEnabled,
    s.onlineEndpoint,
    s.onlineToken,
    s.themeMode,
    s.soundEnabled,
    s.hapticsEnabled,
    s.favoriteFormats.join(','),
    s.presets.map((p) => '${p.id}:${p.name}:${p.targetFormat}').join(','),
    c.coreVersion,
    c.coreUnavailableReason,
  ].join('|');
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, this.embedded = false, this.active = true});
  final bool embedded;
  final bool active;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final TextEditingController _endpointController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();
  bool _loaded = false;
  bool _onlineEnabled = false;
  bool _obscureToken = true;
  bool _savingOnline = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      final settings = HenkaScope.read(context).settings;
      _onlineEnabled = settings.onlineEnabled;
      _endpointController.text = settings.onlineEndpoint;
      _tokenController.text = settings.onlineToken;
    }
  }

  @override
  void dispose() {
    _endpointController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _saveOnline() async {
    if (_savingOnline) return;
    final controller = HenkaScope.read(context);
    setState(() => _savingOnline = true);
    final candidate = controller.settings.copyWith(
      onlineEnabled: _onlineEnabled,
      onlineEndpoint: _endpointController.text.trim(),
      onlineToken: _tokenController.text.trim(),
    );
    try {
      await controller.updateSettings(candidate);
      if (mounted) showSnack(context, _onlineEnabled ? 'Online processing enabled for this HTTPS endpoint.' : 'Online settings saved. Online processing is off.');
    } on OnlineConfigException catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not save online settings: $e');
    } finally {
      if (mounted) setState(() => _savingOnline = false);
    }
  }

  Future<void> _setTheme(String mode) async {
    final controller = HenkaScope.read(context);
    controller.feedback('tap');
    try {
      await controller.updateSettings(controller.settings.copyWith(themeMode: mode));
    } catch (e) {
      if (mounted) showSnack(context, 'Could not change appearance: $e');
    }
  }

  Future<void> _setSound(bool enabled) async {
    final controller = HenkaScope.read(context);
    try {
      await controller.updateSettings(controller.settings.copyWith(soundEnabled: enabled));
      if (enabled) controller.feedback('tap');
    } catch (e) {
      if (mounted) showSnack(context, 'Could not change sound settings: $e');
    }
  }

  Future<void> _setHaptics(bool enabled) async {
    final controller = HenkaScope.read(context);
    try {
      await controller.updateSettings(controller.settings.copyWith(hapticsEnabled: enabled));
      if (enabled) controller.feedback('tap');
    } catch (e) {
      if (mounted) showSnack(context, 'Could not change haptic settings: $e');
    }
  }

  Future<void> _toggleFavorite(String format) async {
    final controller = HenkaScope.read(context);
    controller.feedback('tap');
    try {
      await controller.toggleFavoriteFormat(format);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not update pinned formats: $e');
    }
  }

  Future<void> _purge() async {
    final controller = HenkaScope.read(context);
    final confirmed = await confirmAction(
      context,
      title: 'Purge temporary files?',
      message: 'This deletes Henka\'s cached copies of converted outputs, staged inputs and work files. Files you already saved to your own folders and your history list are kept, but old history items will need to be converted again before saving or sharing.',
      confirmLabel: 'Purge temporary files',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      await controller.purgeTemporaryFiles();
      if (mounted) showSnack(context, 'Temporary files cleared.');
    } on StateError catch (e) {
      if (mounted) showSnack(context, e.message);
    } catch (e) {
      if (mounted) showSnack(context, 'Could not purge temporary files: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<String>(
      enabled: widget.active,
      selector: _settingsSignature,
      builder: (context, controller, _) {
        return _buildBody(context, controller);
      },
    );
  }

  Widget _buildBody(BuildContext context, AppController controller) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final endpointProblem = onlineEndpointError(_endpointController.text, allowInsecureLoopback: controller.allowInsecureLoopback);
    final showEndpointError = _endpointController.text.trim().isNotEmpty && endpointProblem != null;
    final info = controller.deviceInfo;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Settings'),
            Text(kAppVersionLabel, style: theme.textTheme.bodySmall?.copyWith(fontSize: 12)),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          _SettingsCard(
            icon: Icons.shield_outlined,
            title: 'Privacy & storage',
            subtitle: 'Private by default',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const _Bullet(text: 'Henka stages the file you pick in its private app cache, converts it there and keeps the output only until you save, share or clear it.'),
                const SizedBox(height: 8),
                const _Bullet(text: 'On-device conversions never use the network. Format checks, planning, conversion and output validation all happen on this phone.'),
                const SizedBox(height: 8),
                const _Bullet(text: 'Some formats use Android\'s built-in media and document tools. Henka decides what is supported and checks every result before showing it as done.'),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: _purge,
                  icon: const Icon(Icons.cleaning_services_outlined, size: 18),
                  label: const Text('Purge temporary files'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.cloud_outlined,
            title: 'Online processing',
            subtitle: 'Optional · self-hosted · HTTPS only',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.info_outline_rounded, size: 17, color: scheme.secondary),
                          const SizedBox(width: 7),
                          Text('What leaves your phone', style: theme.textTheme.titleSmall?.copyWith(fontSize: 12.5, fontWeight: FontWeight.w800)),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Only when online processing is on AND you confirm each upload. The selected file is sent over HTTPS to the endpoint you configure, converted in a temporary workspace, and that copy is deleted before the result is returned. Passwords, encrypted archives and archive extraction never go online. The server operator can see the file while it is being processed — use a server you trust, ideally your own.',
                        style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.6, height: 1.42, color: scheme.onSurface),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Material(
                  color: Colors.transparent,
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Enable online processing', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    subtitle: Text('Shows a "Process online" switch on eligible targets.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                    value: _onlineEnabled,
                    onChanged: (value) => setState(() => _onlineEnabled = value),
                  ),
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _endpointController,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Server endpoint (HTTPS)',
                    hintText: 'https://henka.example.com',
                    prefixIcon: const Icon(Icons.link_rounded),
                    errorText: showEndpointError ? endpointProblem : null,
                    helperText: showEndpointError ? null : 'Base URL of your self-hosted Henka server, behind an HTTPS reverse proxy. Plain HTTP is rejected.',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _tokenController,
                  obscureText: _obscureToken,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'Access token (optional)',
                    prefixIcon: const Icon(Icons.key_outlined),
                    helperText: 'Sent in the X-Henka-Token header, never in the URL. Stored in app-private settings on this phone.',
                    suffixIcon: IconButton(
                      tooltip: _obscureToken ? 'Show token' : 'Hide token',
                      icon: Icon(_obscureToken ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                      onPressed: () => setState(() => _obscureToken = !_obscureToken),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: _savingOnline ? null : _saveOnline,
                    icon: _savingOnline
                        ? const SizedBox(width: 17, height: 17, child: CircularProgressIndicator(strokeWidth: 2.2, color: Colors.white))
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(_savingOnline ? 'Saving…' : 'Save online settings'),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Self-hosting: run the Henka server from the source repository on any server, bind it to localhost and publish it through Caddy or nginx with TLS. It ships with no paid service and no API keys. Upload limit defaults to 32 MiB and is configurable by the operator.',
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.3, height: 1.42),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.palette_outlined,
            title: 'Appearance',
            subtitle: 'Follows your phone by default',
            child: SegmentedButton<String>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: 'system', label: Text('System'), icon: Icon(Icons.brightness_auto_rounded, size: 17)),
                ButtonSegment(value: 'light', label: Text('Light'), icon: Icon(Icons.light_mode_outlined, size: 17)),
                ButtonSegment(value: 'dark', label: Text('Dark'), icon: Icon(Icons.dark_mode_outlined, size: 17)),
              ],
              selected: {controller.settings.themeMode},
              onSelectionChanged: (value) => _setTheme(value.first),
            ),
          ),
          const SizedBox(height: 14),
          ListenableBuilder(
            listenable: controller.updates,
            builder: (context, _) => _UpdatesCard(controller: controller),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.volume_up_outlined,
            title: 'Sound & haptics',
            subtitle: 'Short, quiet cues',
            child: Column(
              children: [
                Material(
                  color: Colors.transparent,
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Sound effects', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    subtitle: Text('Short original cues for taps, conversion start and finish, saves and errors. Silent in silent or vibrate mode.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                    value: controller.settings.soundEnabled,
                    onChanged: _setSound,
                  ),
                ),
                const Divider(height: 12),
                Material(
                  color: Colors.transparent,
                  child: SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('Haptic feedback', style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                    subtitle: Text('Light vibration on important actions, when supported by the phone.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                    value: controller.settings.hapticsEnabled,
                    onChanged: _setHaptics,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.star_outline_rounded,
            title: 'Pinned formats',
            subtitle: 'Up to ${FormatCatalog.maxFavoriteFormats} one-tap shortcuts on Home',
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final format in FormatCatalog.favoriteFormats)
                  FilterChip(
                    label: Text(FormatCatalog.label(format)),
                    selected: controller.isFavoriteFormat(format),
                    onSelected: (_) => _toggleFavorite(format),
                    selectedColor: scheme.primaryContainer,
                    checkmarkColor: scheme.onPrimaryContainer,
                  ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.bookmark_outline_rounded,
            title: 'Saved presets',
            subtitle: 'Reusable conversion options',
            child: controller.settings.presets.isEmpty
                ? Text('Save a preset from the Convert screen after tuning quality, size or bitrate. It will appear here and on that format\'s options.', style: theme.textTheme.bodySmall?.copyWith(fontSize: 12))
                : Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final preset in controller.settings.presets)
                        InputChip(
                          label: Text('${preset.name} · ${FormatCatalog.label(preset.targetFormat)}'),
                          onDeleted: () async {
                            controller.feedback('tap');
                            await controller.deletePreset(preset.id);
                            if (context.mounted) showSnack(context, 'Preset "${preset.name}" removed');
                          },
                          deleteButtonTooltipMessage: 'Delete preset ${preset.name}',
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 14),
          _SettingsCard(
            icon: Icons.info_outline_rounded,
            title: 'About Henka',
            subtitle: 'Change the format, keep the file',
            child: Column(
              children: [
                const _InfoRow(label: 'App version', value: kAppVersionWithBuild),
                _InfoRow(label: 'Platform', value: info == null ? 'Android' : 'Android${info.sdkInt > 0 ? ' ${info.sdkInt}' : ''}'),
                const _InfoRow(label: 'Privacy', value: 'On-device by default'),
                const SizedBox(height: 8),
                if (controller.coreUnavailableReason.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: InfoBanner(
                      icon: Icons.error_outline_rounded,
                      color: scheme.error,
                      text: 'Conversion is unavailable on this install: ${controller.coreUnavailableReason}',
                    ),
                  ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => showLicensePage(
                      context: context,
                      applicationName: 'Henka',
                      applicationVersion: kAppVersion,
                      applicationIcon: const HenkaMark(size: 48, radius: 14),
                      applicationLegalese: 'Henka is licensed under Apache-2.0. Bundled sound cues are dedicated to the public domain under CC0-1.0. Third-party notices are included.',
                    ),
                    icon: const Icon(Icons.description_outlined, size: 18),
                    label: const Text('Open-source licenses'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: Column(
              children: [
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    HenkaMark(size: 26, radius: 8),
                    const SizedBox(width: 8),
                    Text('Henka', style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.4)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(kAppVersionShort, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _UpdatesCard extends StatelessWidget {
  const _UpdatesCard({required this.controller});
  final AppController controller;

  Future<void> _open(BuildContext context, String? url, String label) async {
    if (url == null || url.isEmpty) return;
    controller.feedback('tap');
    try {
      final ok = await controller.platform.openUrl(url);
      if (!ok && context.mounted) showSnack(context, 'Could not open the $label link.');
    } catch (_) {
      if (context.mounted) showSnack(context, 'Could not open the $label link.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final updates = controller.updates;
    final info = updates.info;
    final Widget body;
    switch (updates.status) {
      case UpdateCheckStatus.idle:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'See whether a newer version is available on GitHub Releases. Henka only checks when you ask, and never downloads or installs an update by itself.',
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, height: 1.42, color: scheme.onSurface),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () {
                  controller.feedback('tap');
                  updates.check();
                },
                icon: const Icon(Icons.system_update_alt_rounded, size: 18),
                label: const Text('Check for updates'),
              ),
            ),
          ],
        );
      case UpdateCheckStatus.checking:
        body = Row(
          children: [
            const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2.2)),
            const SizedBox(width: 12),
            Expanded(
              child: Text('Checking GitHub Releases…', style: theme.textTheme.bodySmall?.copyWith(fontSize: 12.5, color: scheme.onSurface)),
            ),
          ],
        );
      case UpdateCheckStatus.upToDate:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.tertiaryContainer.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.check_circle_rounded, size: 20, color: scheme.onTertiaryContainer),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text("You're up to date", style: theme.textTheme.titleSmall?.copyWith(fontSize: 13, fontWeight: FontWeight.w800, color: scheme.onTertiaryContainer)),
                        const SizedBox(height: 2),
                        Text(
                          info?.latestVersion == null
                              ? 'Installed $kAppVersion · no stable releases published yet'
                              : 'Installed $kAppVersion · latest release ${info!.latestVersion}',
                          style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5, color: scheme.onTertiaryContainer),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () {
                controller.feedback('tap');
                updates.check();
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Check again'),
            ),
          ],
        );
      case UpdateCheckStatus.available:
        final current = info?.currentVersion ?? kAppVersion;
        final latest = info?.latestVersion ?? '';
        final notes = (info?.releaseNotes ?? '').trim();
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: scheme.secondaryContainer.withValues(alpha: 0.6),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.new_releases_outlined, size: 19, color: scheme.secondary),
                      const SizedBox(width: 8),
                      Text('Update available', style: theme.textTheme.titleSmall?.copyWith(fontSize: 13, fontWeight: FontWeight.w800)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    'Installed $current · Available $latest',
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, fontWeight: FontWeight.w700, color: scheme.onSurface),
                  ),
                  if (info?.apkSize != null) ...[
                    const SizedBox(height: 2),
                    Text(
                      '${info?.downloadName ?? 'APK'} · ${FormatCatalog.formatBytes(info!.apkSize!)}',
                      style: theme.textTheme.bodySmall?.copyWith(fontSize: 11),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text("What's new", style: theme.textTheme.titleSmall?.copyWith(fontSize: 12.5, fontWeight: FontWeight.w800)),
            const SizedBox(height: 5),
            Container(
              width: double.infinity,
              constraints: const BoxConstraints(maxHeight: 170),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: scheme.surfaceContainerLow,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: SingleChildScrollView(
                child: Text(
                  notes.isEmpty ? 'See the release page on GitHub for details.' : notes,
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.8, height: 1.42, color: scheme.onSurface),
                ),
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (info?.downloadUrl != null)
                  FilledButton.icon(
                    onPressed: () => _open(context, info?.downloadUrl, 'download'),
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('Download APK'),
                  ),
                if (info?.releaseUrl != null)
                  OutlinedButton.icon(
                    onPressed: () => _open(context, info?.releaseUrl, 'release page'),
                    icon: const Icon(Icons.open_in_new_rounded, size: 17),
                    label: const Text('Release page'),
                  ),
                if (info?.checksumUrl != null)
                  TextButton.icon(
                    onPressed: () => _open(context, info?.checksumUrl, 'checksum'),
                    icon: const Icon(Icons.fingerprint_rounded, size: 17),
                    label: const Text('SHA-256'),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Links open in your browser. Henka never downloads or installs updates automatically; verify the SHA-256 before installing.',
              style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.2, height: 1.4),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                controller.feedback('tap');
                updates.check();
              },
              icon: const Icon(Icons.refresh_rounded, size: 17),
              label: const Text('Check again'),
            ),
          ],
        );
      case UpdateCheckStatus.error:
        body = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InfoBanner(
              icon: Icons.cloud_off_rounded,
              color: scheme.error,
              text: updates.errorMessage ?? 'Could not check for updates right now.',
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: () {
                controller.feedback('tap');
                updates.check();
              },
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Try again'),
            ),
          ],
        );
    }
    return _SettingsCard(
      icon: Icons.system_update_alt_rounded,
      title: 'Updates',
      subtitle: 'Checks GitHub Releases · never installs automatically',
      child: body,
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.icon, required this.title, required this.subtitle, required this.child});
  final IconData icon;
  final String title;
  final String subtitle;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.cardTheme.color ?? scheme.surface,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(color: scheme.primaryContainer.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(12)),
                child: Icon(icon, color: scheme.onPrimaryContainer, size: 20),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, fontSize: 16)),
                    Text(subtitle, style: theme.textTheme.bodySmall?.copyWith(fontSize: 11.5)),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Container(width: 5, height: 5, decoration: BoxDecoration(color: scheme.primary, shape: BoxShape.circle)),
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall?.copyWith(fontSize: 12, height: 1.42, color: scheme.onSurface))),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 104, child: Text(label, style: theme.textTheme.bodySmall?.copyWith(fontSize: 12))),
          Expanded(child: Text(value, style: theme.textTheme.bodySmall?.copyWith(fontSize: 12, fontWeight: FontWeight.w600, color: scheme.onSurface))),
        ],
      ),
    );
  }
}
