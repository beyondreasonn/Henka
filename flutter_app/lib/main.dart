import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'licenses.dart';
import 'state/app_controller.dart';
import 'theme/henka_theme.dart';
import 'ui/common.dart';
import 'ui/history_screen.dart';
import 'ui/home_screen.dart';
import 'ui/queue_screen.dart';
import 'ui/settings_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  registerBundledLicenses();
  runApp(const HenkaApp());
}

ThemeMode _modeFor(String mode) {
  switch (mode) {
    case 'light':
      return ThemeMode.light;
    case 'dark':
      return ThemeMode.dark;
    default:
      return ThemeMode.system;
  }
}

class HenkaApp extends StatefulWidget {
  const HenkaApp({super.key, this.controller});

  /// Tests inject a controller wired to the host Rust library and a fake platform channel.
  final AppController? controller;

  @override
  State<HenkaApp> createState() => _HenkaAppState();
}

class _HenkaAppState extends State<HenkaApp> {
  late final AppController _controller;
  late final bool _ownsController;
  ThemeMode _themeMode = ThemeMode.system;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController();
    _themeMode = _modeFor(_controller.settings.themeMode);
    // Only theme changes rebuild MaterialApp. Queue/progress notifications never do.
    _controller.addListener(_onControllerChanged);
    unawaited(_controller.init());
  }

  void _onControllerChanged() {
    final next = _modeFor(_controller.settings.themeMode);
    if (next != _themeMode && mounted) {
      setState(() => _themeMode = next);
    }
  }

  @override
  void dispose() {
    _controller.removeListener(_onControllerChanged);
    if (_ownsController) _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return HenkaScope(
      controller: _controller,
      child: MaterialApp(
        title: 'Henka',
        debugShowCheckedModeBanner: false,
        theme: HenkaTheme.lightTheme,
        darkTheme: HenkaTheme.darkTheme,
        themeMode: _themeMode,
        themeAnimationDuration: const Duration(milliseconds: 220),
        themeAnimationCurve: Curves.easeOutCubic,
        home: const _LaunchGate(),
      ),
    );
  }
}

/// Shows the branded splash while the controller loads settings, paths and the core version,
/// then cross-fades into the four-tab shell.
class _LaunchGate extends StatelessWidget {
  const _LaunchGate();

  @override
  Widget build(BuildContext context) {
    return HenkaWatch<bool>(
      selector: (controller) => controller.initialized,
      builder: (context, controller, ready) {
        return AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          switchInCurve: Curves.easeOutCubic,
          switchOutCurve: Curves.easeInCubic,
          child: ready
              ? const HenkaShell(key: ValueKey('henka-shell'))
              : const _SplashScreen(key: ValueKey('henka-splash')),
        );
      },
    );
  }
}

class _SplashScreen extends StatefulWidget {
  const _SplashScreen({super.key});

  @override
  State<_SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<_SplashScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 760),
  )..forward();

  late final Animation<double> _fade = CurvedAnimation(parent: _controller, curve: const Interval(0.0, 0.7, curve: Curves.easeOut));
  late final Animation<double> _scale = Tween<double>(begin: 0.88, end: 1.0).animate(
    CurvedAnimation(parent: _controller, curve: const Interval(0.0, 0.8, curve: Curves.easeOutBack)),
  );
  late final Animation<Offset> _slide = Tween<Offset>(begin: const Offset(0, 0.12), end: Offset.zero).animate(
    CurvedAnimation(parent: _controller, curve: const Interval(0.25, 1.0, curve: Curves.easeOutCubic)),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: HenkaColors.heroEnd,
      body: Semantics(
        label: 'Starting Henka',
        child: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF322D27), HenkaColors.heroEnd, Color(0xFF080707)],
              stops: [0.0, 0.55, 1.0],
            ),
          ),
          child: Stack(
            children: [
              Positioned(
                top: -120,
                right: -100,
                child: IgnorePointer(
                  child: Container(
                    width: 320,
                    height: 320,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      gradient: RadialGradient(colors: [
                        HenkaColors.heroGlow.withValues(alpha: 0.36),
                        Colors.transparent,
                      ]),
                    ),
                  ),
                ),
              ),
              SafeArea(
                child: Center(
                  child: FadeTransition(
                    opacity: _fade,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SlideTransition(
                          position: _slide,
                          child: ScaleTransition(
                            scale: _scale,
                            child: Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color: Colors.white.withValues(alpha: 0.07),
                                borderRadius: BorderRadius.circular(32),
                                border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
                              ),
                              child: const HenkaMark(
                                size: 76,
                                background: Color(0xFFF5F1E8),
                                foreground: HenkaColors.ink,
                                accent: HenkaColors.persimmon,
                                radius: 24,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 26),
                        const Text(
                          'Henka',
                          style: TextStyle(color: Color(0xFFF7F3EB), fontSize: 34, fontWeight: FontWeight.w900, letterSpacing: -1.4, height: 1.05),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Change the format. Keep the file.',
                          style: TextStyle(color: Colors.white.withValues(alpha: 0.68), fontSize: 13.5, fontWeight: FontWeight.w500, letterSpacing: 0.1),
                        ),
                        const SizedBox(height: 34),
                        SizedBox(
                          width: 128,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(99),
                            child: LinearProgressIndicator(
                              minHeight: 3,
                              backgroundColor: Colors.white.withValues(alpha: 0.12),
                              valueColor: AlwaysStoppedAnimation<Color>(Colors.white.withValues(alpha: 0.86)),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Four-tab shell: Home, Queue, History and Settings. Tabs are built on first visit and
/// offstage tabs stop listening to controller changes, so progress ticks only repaint the
/// visible screen.
class HenkaShell extends StatefulWidget {
  const HenkaShell({super.key});

  @override
  State<HenkaShell> createState() => _HenkaShellState();
}

class _HenkaShellState extends State<HenkaShell> {
  int _index = 0;
  final Set<int> _visited = {0};

  void _select(int value) {
    if (value == _index) return;
    HenkaScope.read(context).feedback('tap');
    setState(() {
      _index = value;
      _visited.add(value);
    });
  }

  void _showQueue() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (!mounted) return;
    if (_index == 1) {
      setState(() => _visited.add(1));
    } else {
      _select(1);
    }
  }

  void _showHome() {
    Navigator.of(context).popUntil((route) => route.isFirst);
    if (!mounted) return;
    if (_index == 0) {
      setState(() => _visited.add(0));
    } else {
      _select(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          HomeScreen(onShowQueue: _showQueue, active: _index == 0),
          _visited.contains(1)
              ? QueueScreen(onConvertAnother: _showHome, embedded: true, active: _index == 1)
              : const SizedBox.shrink(),
          _visited.contains(2)
              ? HistoryScreen(embedded: true, active: _index == 2)
              : const SizedBox.shrink(),
          _visited.contains(3)
              ? SettingsScreen(embedded: true, active: _index == 3)
              : const SizedBox.shrink(),
        ],
      ),
      bottomNavigationBar: HenkaWatch<int>(
        selector: (controller) => controller.activeCount,
        builder: (context, controller, active) {
          final scheme = Theme.of(context).colorScheme;
          return SafeArea(
            minimum: const EdgeInsets.fromLTRB(14, 0, 14, 10),
            child: Container(
              decoration: BoxDecoration(
                color: theme.cardTheme.color ?? scheme.surface,
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: scheme.outlineVariant),
                boxShadow: [
                  BoxShadow(
                    color: scheme.shadow.withValues(alpha: scheme.brightness == Brightness.dark ? 0.45 : 0.10),
                    blurRadius: 22,
                    offset: const Offset(0, 8),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(28),
                child: NavigationBar(
                  selectedIndex: _index,
                  onDestinationSelected: _select,
                  destinations: [
                    const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home_rounded), label: 'Home'),
                    NavigationDestination(
                      icon: Badge(
                        isLabelVisible: active > 0,
                        label: Text('$active'),
                        backgroundColor: scheme.secondary,
                        textColor: scheme.onSecondary,
                        child: const Icon(Icons.tune_rounded),
                      ),
                      selectedIcon: Badge(
                        isLabelVisible: active > 0,
                        label: Text('$active'),
                        backgroundColor: scheme.secondary,
                        textColor: scheme.onSecondary,
                        child: const Icon(Icons.tune_rounded),
                      ),
                      label: 'Queue',
                    ),
                    const NavigationDestination(icon: Icon(Icons.history_rounded), selectedIcon: Icon(Icons.history_rounded), label: 'History'),
                    const NavigationDestination(icon: Icon(Icons.settings_outlined), selectedIcon: Icon(Icons.settings_rounded), label: 'Settings'),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
