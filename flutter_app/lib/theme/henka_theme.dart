import 'package:material_ui/material_ui.dart';

/// Henka's visual language: warm porcelain and ink with a persimmon accent.
///
/// The palette is intentionally monochrome at the core (ink buttons, paper surfaces) so
/// file-category colours and conversion status stay meaningful. Both themes are built once
/// and cached, which keeps theme switching free of `ThemeData` reconstruction.
class HenkaColors {
  // Brand icon colours: the launcher PNGs and in-app HenkaMark use these exact values.
  static const iconBackground = Color(0xFF0E5C54);
  static const iconForeground = Color(0xFFFFFFFF);
  static const iconAccent = Color(0xFFE87845);

  // Accent + status colours shared by both themes.
  static const persimmon = Color(0xFFD9683A);
  static const vermilion = persimmon;
  static const success = Color(0xFF1F7A58);
  static const warning = Color(0xFFA85A12);
  static const danger = Color(0xFFBA1A1A);

  // Light palette: fresh porcelains with a deep teal core.
  static const paper = Color(0xFFF3F7F5);
  static const paperCard = Color(0xFFFFFFFF);
  static const ink = Color(0xFF10201D);
  static const inkMuted = Color(0xFF5B6B66);
  static const line = Color(0xFFDCE5E1);
  static const matcha = Color(0xFF0E5C54);
  static const matchaBright = Color(0xFF1B7A70);
  static const matchaDark = Color(0xFF083B36);

  // Dark palette: deep green-black with mint and warm coral accents.
  static const darkBg = Color(0xFF0B1514);
  static const darkCard = Color(0xFF12201E);
  static const darkLine = Color(0xFF223532);

  // Hero / splash gradient (teal evening in both themes).
  static const heroStart = Color(0xFF174841);
  static const heroEnd = Color(0xFF081311);
  static const darkHeroStart = Color(0xFF1A4F47);
  static const darkHeroEnd = Color(0xFF091614);
  static const heroGlow = Color(0xFFF08A5D);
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
      primary: HenkaColors.iconBackground,
      onPrimary: Colors.white,
      primaryContainer: Color(0xFFCDEBE4),
      onPrimaryContainer: Color(0xFF032B26),
      secondary: HenkaColors.persimmon,
      onSecondary: Colors.white,
      secondaryContainer: Color(0xFFFFE2D4),
      onSecondaryContainer: Color(0xFF4A1704),
      tertiary: Color(0xFF1F6F86),
      onTertiary: Colors.white,
      tertiaryContainer: Color(0xFFCBE9F2),
      onTertiaryContainer: Color(0xFF042F3A),
      error: HenkaColors.danger,
      onError: Colors.white,
      errorContainer: Color(0xFFFFDAD6),
      onErrorContainer: Color(0xFF410002),
      surface: HenkaColors.paper,
      onSurface: HenkaColors.ink,
      surfaceContainerLowest: Colors.white,
      surfaceContainerLow: Color(0xFFFAFCFB),
      surfaceContainer: Color(0xFFEEF3F1),
      surfaceContainerHigh: Color(0xFFE6EEEB),
      surfaceContainerHighest: Color(0xFFDDE6E3),
      onSurfaceVariant: HenkaColors.inkMuted,
      outline: Color(0xFFB2C2BC),
      outlineVariant: HenkaColors.line,
      shadow: Color(0x1F0E201D),
      scrim: Color(0x99101C1A),
      inverseSurface: Color(0xFF26332F),
      onInverseSurface: Color(0xFFF0F5F3),
      inversePrimary: Color(0xFF8DD3C5),
    );
    return _base(scheme, HenkaColors.paper, HenkaColors.paperCard, HenkaColors.line);
  }

  static ThemeData _dark() {
    const scheme = ColorScheme(
      brightness: Brightness.dark,
      primary: Color(0xFF8DD3C5),
      onPrimary: Color(0xFF062722),
      primaryContainer: Color(0xFF1B3B35),
      onPrimaryContainer: Color(0xFFCDEBE4),
      secondary: Color(0xFFFF9A6C),
      onSecondary: Color(0xFF4A1704),
      secondaryContainer: Color(0xFF4A2418),
      onSecondaryContainer: Color(0xFFFFDBCB),
      tertiary: Color(0xFF7FC8DC),
      onTertiary: Color(0xFF042F3A),
      tertiaryContainer: Color(0xFF1A404A),
      onTertiaryContainer: Color(0xFFCBE9F2),
      error: Color(0xFFFFB4AB),
      onError: Color(0xFF690005),
      errorContainer: Color(0xFF93000A),
      onErrorContainer: Color(0xFFFFDAD6),
      surface: HenkaColors.darkBg,
      onSurface: Color(0xFFECF4F1),
      surfaceContainerLowest: Color(0xFF07100F),
      surfaceContainerLow: Color(0xFF0F1B19),
      surfaceContainer: Color(0xFF152321),
      surfaceContainerHigh: Color(0xFF1C2C29),
      surfaceContainerHighest: Color(0xFF233633),
      onSurfaceVariant: Color(0xFFA6B9B3),
      outline: Color(0xFF6E837D),
      outlineVariant: HenkaColors.darkLine,
      shadow: Color(0x99000000),
      scrim: Color(0xCC000000),
      inverseSurface: Color(0xFFECF4F1),
      onInverseSurface: Color(0xFF10201D),
      inversePrimary: Color(0xFF0E5C54),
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
        backgroundColor: isDark ? const Color(0xFFECF4F1) : HenkaColors.ink,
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
        decoration: BoxDecoration(color: isDark ? const Color(0xFFECF4F1) : HenkaColors.ink, borderRadius: BorderRadius.circular(10)),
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
