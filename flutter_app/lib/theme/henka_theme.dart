import 'package:material_ui/material_ui.dart';

/// Henka's visual language: warm porcelain and ink with a persimmon accent.
///
/// The palette is intentionally monochrome at the core (ink buttons, paper surfaces) so
/// file-category colours and conversion status stay meaningful. Both themes are built once
/// and cached, which keeps theme switching free of `ThemeData` reconstruction.
class HenkaColors {
  // Accent + status colours shared by both themes.
  static const persimmon = Color(0xFFEE5A2C);
  static const vermilion = persimmon;
  static const success = Color(0xFF1E7A55);
  static const warning = Color(0xFFB25A12);
  static const danger = Color(0xFFBA1A1A);

  // Light palette.
  static const paper = Color(0xFFF4F1EA);
  static const paperCard = Color(0xFFFFFEFA);
  static const ink = Color(0xFF161513);
  static const inkMuted = Color(0xFF65625B);
  static const line = Color(0xFFE2DDD2);
  static const matcha = ink;
  static const matchaBright = Color(0xFF34312C);
  static const matchaDark = Color(0xFF0D0C0B);

  // Dark palette.
  static const darkBg = Color(0xFF0B0B0C);
  static const darkCard = Color(0xFF141416);
  static const darkLine = Color(0xFF2B2A2D);

  // Hero gradient (dark in both themes, like a printed card).
  static const heroStart = Color(0xFF272420);
  static const heroEnd = Color(0xFF0E0D0C);
  static const darkHeroStart = Color(0xFF2C2824);
  static const darkHeroEnd = Color(0xFF100F0E);
  static const heroGlow = Color(0xFFFF6A3D);
}

class HenkaTheme {
  /// Building a Material [ThemeData] costs roughly half a millisecond on the test host,
  /// and far more on a phone. The two themes are static, so switching never reconstructs
  /// or invalidates them.
  static final ThemeData lightTheme = _light();
  static final ThemeData darkTheme = _dark();

  static ThemeData light() => lightTheme;
  static ThemeData dark() => darkTheme;

  static ThemeData _light() {
    const scheme = ColorScheme(
      brightness: Brightness.light,
      primary: HenkaColors.ink,
      onPrimary: Colors.white,
      primaryContainer: Color(0xFFFCE2D8),
      onPrimaryContainer: Color(0xFF571A06),
      secondary: HenkaColors.persimmon,
      onSecondary: Colors.white,
      secondaryContainer: Color(0xFFFFE5DB),
      onSecondaryContainer: Color(0xFF521605),
      tertiary: Color(0xFF0E6C5B),
      onTertiary: Colors.white,
      tertiaryContainer: Color(0xFFCBE9E1),
      onTertiaryContainer: Color(0xFF03342B),
      error: HenkaColors.danger,
      onError: Colors.white,
      errorContainer: Color(0xFFFFDAD6),
      onErrorContainer: Color(0xFF410002),
      surface: HenkaColors.paper,
      onSurface: HenkaColors.ink,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Color(0xFFFAF8F2),
      surfaceContainer: Color(0xFFF0EDE5),
      surfaceContainerHigh: Color(0xFFEAE6DC),
      surfaceContainerHighest: Color(0xFFE3DED3),
      onSurfaceVariant: HenkaColors.inkMuted,
      outline: Color(0xFFB9B4A9),
      outlineVariant: HenkaColors.line,
      shadow: Color(0x1F1A1612),
      scrim: Color(0x99120F0C),
      inverseSurface: Color(0xFF2F2E2B),
      onInverseSurface: Color(0xFFF6F2EA),
      inversePrimary: Color(0xFFD6D1C7),
    );
    return _base(scheme, HenkaColors.paper, HenkaColors.paperCard, HenkaColors.line);
  }

  static ThemeData _dark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFFF5F1E8),
      onPrimary: Color(0xFF1A1917),
      primaryContainer: Color(0xFF2C2A26),
      onPrimaryContainer: Color(0xFFF5F1E8),
      secondary: Color(0xFFFF7D55),
      onSecondary: Color(0xFF3F0F00),
      secondaryContainer: Color(0xFF4C1E10),
      onSecondaryContainer: Color(0xFFFFD9CC),
      tertiary: Color(0xFF7FD7C4),
      onTertiary: Color(0xFF00382E),
      tertiaryContainer: Color(0xFF0D4C40),
      onTertiaryContainer: Color(0xFFA7F2E3),
      error: Color(0xFFFFB4AB),
      onError: Color(0xFF690005),
      errorContainer: Color(0xFF93000A),
      onErrorContainer: Color(0xFFFFDAD6),
      surface: HenkaColors.darkBg,
      onSurface: Color(0xFFF4F0E8),
      surfaceContainerLowest: Color(0xFF08080A),
      surfaceContainerLow: Color(0xFF151517),
      surfaceContainer: Color(0xFF1B1B1E),
      surfaceContainerHigh: Color(0xFF242427),
      surfaceContainerHighest: Color(0xFF2D2D31),
      onSurfaceVariant: Color(0xFFACA79E),
      outline: Color(0xFF78736B),
      outlineVariant: HenkaColors.darkLine,
      shadow: Color(0x99000000),
      scrim: Color(0xCC000000),
      inverseSurface: Color(0xFFF4F0E8),
      onInverseSurface: Color(0xFF1A1917),
      inversePrimary: Color(0xFF1C1B19),
    );
    return _base(scheme, HenkaColors.darkBg, HenkaColors.darkCard, HenkaColors.darkLine);
  }

  static ThemeData _base(ColorScheme scheme, Color bg, Color card, Color line) {
    final isDark = scheme.brightness == Brightness.dark;
    final base = ThemeData(
      useMaterial3: true,
      colorScheme: scheme,
      scaffoldBackgroundColor: bg,
      canvasColor: bg,
      brightness: scheme.brightness,
      visualDensity: VisualDensity.standard,
      splashFactory: InkSparkle.splashFactory,
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
        },
      ),
    );
    final text = base.textTheme.copyWith(
      displaySmall: base.textTheme.displaySmall?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -1.4, color: scheme.onSurface),
      headlineMedium: base.textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -1.0, color: scheme.onSurface),
      headlineSmall: base.textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.7, color: scheme.onSurface),
      titleLarge: base.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w900, letterSpacing: -0.5, color: scheme.onSurface),
      titleMedium: base.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800, letterSpacing: -0.2, color: scheme.onSurface),
      titleSmall: base.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700, letterSpacing: -0.1, color: scheme.onSurface),
      bodyLarge: base.textTheme.bodyLarge?.copyWith(height: 1.38, color: scheme.onSurface),
      bodyMedium: base.textTheme.bodyMedium?.copyWith(height: 1.42, color: scheme.onSurfaceVariant),
      bodySmall: base.textTheme.bodySmall?.copyWith(height: 1.38, color: scheme.onSurfaceVariant),
      labelLarge: base.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 0.05),
      labelMedium: base.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 0.05),
    );
    return base.copyWith(
      textTheme: text,
      appBarTheme: AppBarTheme(
        backgroundColor: bg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: scheme.onSurface,
        elevation: 0,
        scrolledUnderElevation: 0,
        centerTitle: false,
        titleSpacing: 20,
        titleTextStyle: text.titleLarge?.copyWith(fontSize: 25, fontWeight: FontWeight.w900, letterSpacing: -0.8, color: scheme.onSurface),
      ),
      cardTheme: CardThemeData(
        color: card,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(26),
          side: BorderSide(color: line),
        ),
      ),
      navigationBarTheme: NavigationBarThemeData(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        height: 66,
        indicatorColor: scheme.primary,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        indicatorShape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        labelTextStyle: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return text.labelMedium?.copyWith(
            color: selected ? scheme.onSurface : scheme.onSurfaceVariant,
            fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
            fontSize: 11.5,
          );
        }),
        iconTheme: WidgetStateProperty.resolveWith((states) {
          final selected = states.contains(WidgetState.selected);
          return IconThemeData(color: selected ? scheme.onPrimary : scheme.onSurfaceVariant, size: 23);
        }),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          minimumSize: const Size(48, 52),
          elevation: 0,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          textStyle: text.labelLarge?.copyWith(fontSize: 15, fontWeight: FontWeight.w800),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(48, 48),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          side: BorderSide(color: line),
          foregroundColor: scheme.onSurface,
          backgroundColor: card,
          textStyle: text.labelLarge,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          minimumSize: const Size(44, 44),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          textStyle: text.labelLarge,
        ),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: ButtonStyle(
          side: WidgetStateProperty.all(BorderSide(color: line)),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected) ? scheme.primary : card;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            return states.contains(WidgetState.selected) ? scheme.onPrimary : scheme.onSurface;
          }),
          shape: WidgetStateProperty.all(RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
          textStyle: WidgetStateProperty.all(text.labelMedium?.copyWith(fontWeight: FontWeight.w800)),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: isDark ? scheme.surfaceContainerLow : card,
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: line)),
        enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: line)),
        focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: scheme.primary, width: 1.6)),
        errorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: scheme.error)),
        focusedErrorBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide(color: scheme.error, width: 1.5)),
        labelStyle: TextStyle(color: scheme.onSurfaceVariant),
        helperStyle: text.bodySmall,
        prefixIconColor: scheme.onSurfaceVariant,
        suffixIconColor: scheme.onSurfaceVariant,
      ),
      chipTheme: base.chipTheme.copyWith(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999), side: BorderSide(color: line)),
        side: BorderSide(color: line),
        backgroundColor: card,
        selectedColor: scheme.primary,
        checkmarkColor: scheme.onPrimary,
        labelStyle: text.labelMedium?.copyWith(color: scheme.onSurface, fontWeight: FontWeight.w700),
        secondaryLabelStyle: text.labelMedium?.copyWith(color: scheme.onPrimary, fontWeight: FontWeight.w800),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        trackHeight: 5,
        activeTrackColor: scheme.secondary,
        inactiveTrackColor: scheme.surfaceContainerHighest,
        thumbColor: scheme.onSurface,
        overlayColor: scheme.secondary.withValues(alpha: 0.14),
        valueIndicatorColor: scheme.onSurface,
        valueIndicatorTextStyle: TextStyle(color: scheme.surface, fontWeight: FontWeight.w800),
      ),
      dividerTheme: DividerThemeData(color: line, thickness: 1, space: 1),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: isDark ? const Color(0xFFF4F0E8) : HenkaColors.ink,
        contentTextStyle: TextStyle(color: isDark ? HenkaColors.ink : Colors.white, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
        titleTextStyle: text.titleLarge?.copyWith(fontWeight: FontWeight.w900, color: scheme.onSurface),
        contentTextStyle: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: card,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: scheme.secondary,
        linearTrackColor: scheme.surfaceContainerHighest,
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? scheme.onPrimary : scheme.outline),
        trackColor: WidgetStateProperty.resolveWith((states) => states.contains(WidgetState.selected) ? scheme.primary : scheme.surfaceContainerHighest),
        trackOutlineColor: WidgetStateProperty.all(Colors.transparent),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(color: isDark ? const Color(0xFFF4F0E8) : HenkaColors.ink, borderRadius: BorderRadius.circular(10)),
        textStyle: TextStyle(color: isDark ? HenkaColors.ink : Colors.white, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

/// Soft ambient wash for the Home header. A quiet radial glow plus a top fade — no shaders,
/// no blur passes, and only two inert positioned containers.
class HenkaBackdrop extends StatelessWidget {
  const HenkaBackdrop({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = scheme.brightness == Brightness.dark;
    return Stack(
      children: [
        Positioned(
          top: -170,
          right: -130,
          child: IgnorePointer(
            child: Container(
              width: 340,
              height: 340,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  (dark ? HenkaColors.heroGlow : HenkaColors.persimmon).withValues(alpha: dark ? 0.22 : 0.16),
                  Colors.transparent,
                ]),
              ),
            ),
          ),
        ),
        Positioned(
          top: 360,
          left: -170,
          child: IgnorePointer(
            child: Container(
              width: 320,
              height: 320,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  (dark ? const Color(0xFF2C7C6A) : const Color(0xFF9AD1C5)).withValues(alpha: dark ? 0.14 : 0.16),
                  Colors.transparent,
                ]),
              ),
            ),
          ),
        ),
        child,
      ],
    );
  }
}
