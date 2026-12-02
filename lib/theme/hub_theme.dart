import 'package:flutter/material.dart';

import '../hub_settings.dart';

/// IceDragon Glass palette for Dark Midnight Ice & Light Frosted Ice themes.
abstract final class DarkGlassPalette {
  // Calm surfaces keep the interface legible and make content the visual focus.
  static const bgTop = Color(0xFF0B1220);
  static const bgMid = Color(0xFF101A2A);
  static const bgBottom = Color(0xFF0A101B);

  // Harmonious matching palette: Ice Cyber & Arctic Aurora
  static const cyan = Color(0xFF61D4FF);
  static const purple = Color(0xFFA78BFA);
  static const mint = Color(0xFF54D6A2);
  static const amber = Color(0xFFF5BF5F);
  static const coral = Color(0xFFFF7C8A);
  static const ruby = Color(0xFFF15B6C);
  static const blue = Color(0xFF6EA8FE);

  static const text = Colors.white;
  static const muted = Color(0xFFA8B4C7);

  static const glassFill = Color(0xFF151F2E);
  static const glassFillElevated = Color(0xFF1C293A);
  static const glassBorder = Color(0xFF26384C);
  static const glassBorderBright = Color(0xFF3F6383);

  static const cardSurface = Color(0xFF151F2E);
  static const cardBorder = Color(0xFF26384C);

  static const lightBgTop = Color(0xFFF6F8FC);
  static const lightBgBottom = Color(0xFFF6F8FC);
  static const lightCard = Color(0xFFFFFFFF);
  static const lightBorder = Color(0xFFE1E7F0);
}

ThemeData _finishGlassTheme(
  ThemeData base, {
  required bool dark,
  required Color scaffoldBg,
  required Color navBg,
  required Color menuBg,
  required Color borderColor,
  required Color inputFill,
  required Color textMuted,
}) {
  final scheme = base.colorScheme;
  return base.copyWith(
    scaffoldBackgroundColor: scaffoldBg,
    appBarTheme: AppBarTheme(
      backgroundColor: scaffoldBg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleSpacing: 20,
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.2,
        color: scheme.onSurface,
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: dark ? DarkGlassPalette.cardSurface : DarkGlassPalette.lightCard,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: borderColor),
      ),
    ),
    dividerTheme: DividerThemeData(
      color: dark ? const Color(0x1CFFFFFF) : const Color(0x161E2B58),
      thickness: 1,
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 66,
      backgroundColor: navBg,
      surfaceTintColor: Colors.transparent,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      indicatorColor: dark
          ? DarkGlassPalette.cyan.withValues(alpha: 0.18)
          : DarkGlassPalette.purple.withValues(alpha: 0.12),
      indicatorShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: dark
              ? DarkGlassPalette.cyan.withValues(alpha: 0.34)
              : DarkGlassPalette.purple.withValues(alpha: 0.25),
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 22,
          color: selected
              ? (dark ? DarkGlassPalette.cyan : DarkGlassPalette.purple)
              : textMuted,
        );
      }),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return base.textTheme.labelSmall?.copyWith(
          fontSize: 11.5,
          height: 1.1,
          color: selected ? scheme.onSurface : textMuted,
          fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
        );
      }),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        ),
        side: WidgetStatePropertyAll(BorderSide(color: borderColor)),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return dark
                ? DarkGlassPalette.purple.withValues(alpha: 0.28)
                : DarkGlassPalette.purple.withValues(alpha: 0.14);
          }
          return inputFill;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return dark ? Colors.white : DarkGlassPalette.purple;
          }
          return scheme.onSurface;
        }),
        textStyle: WidgetStatePropertyAll(
          base.textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700),
        ),
      ),
    ),
    chipTheme: base.chipTheme.copyWith(
      backgroundColor: inputFill,
      selectedColor: dark
          ? DarkGlassPalette.cyan.withValues(alpha: 0.20)
          : DarkGlassPalette.purple.withValues(alpha: 0.14),
      side: BorderSide(color: borderColor),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      labelStyle: base.textTheme.labelMedium?.copyWith(
        fontWeight: FontWeight.w600,
        color: scheme.onSurface,
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        side: BorderSide(color: borderColor),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        textStyle: const TextStyle(fontWeight: FontWeight.w700),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: menuBg,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: menuBg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: borderColor),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: menuBg,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: borderColor),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: inputFill,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: borderColor),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(color: borderColor),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide(
          color: dark ? DarkGlassPalette.cyan : DarkGlassPalette.purple,
          width: 1.6,
        ),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: dark ? const Color(0xFF161F3E) : const Color(0xFF1A2340),
      contentTextStyle: base.textTheme.bodyMedium?.copyWith(
        color: Colors.white,
        fontWeight: FontWeight.w600,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: dark ? DarkGlassPalette.cardBorder : Colors.transparent,
        ),
      ),
    ),
  );
}

ThemeData buildDarkGlassTheme([String? fontFamily]) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: DarkGlassPalette.purple,
        brightness: Brightness.dark,
      ).copyWith(
        primary: DarkGlassPalette.purple,
        secondary: DarkGlassPalette.cyan,
        tertiary: DarkGlassPalette.mint,
        surface: DarkGlassPalette.bgBottom,
        surfaceContainer: DarkGlassPalette.cardSurface,
        surfaceContainerHigh: DarkGlassPalette.glassFillElevated,
        surfaceContainerHighest: const Color(0xFF243347),
        onSurface: Colors.white,
        onSurfaceVariant: DarkGlassPalette.muted,
        outline: DarkGlassPalette.cardBorder,
        outlineVariant: DarkGlassPalette.cardBorder,
        secondaryContainer: DarkGlassPalette.cyan.withValues(alpha: 0.18),
        onSecondaryContainer: Colors.white,
        primaryContainer: DarkGlassPalette.purple.withValues(alpha: 0.24),
        onPrimaryContainer: const Color(0xFFECE9FF),
      );

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: fontFamily,
  );

  return _finishGlassTheme(
    base,
    dark: true,
    scaffoldBg: DarkGlassPalette.bgBottom,
    navBg: const Color(0xE8090E20),
    menuBg: DarkGlassPalette.cardSurface,
    borderColor: DarkGlassPalette.cardBorder,
    inputFill: Colors.white.withValues(alpha: 0.05),
    textMuted: DarkGlassPalette.muted,
  );
}

ThemeData buildLightGlassTheme([String? fontFamily]) {
  final scheme =
      ColorScheme.fromSeed(
        seedColor: DarkGlassPalette.purple,
        brightness: Brightness.light,
      ).copyWith(
        primary: const Color(0xFF5A45EE),
        secondary: const Color(0xFF0095CC),
        tertiary: const Color(0xFF00A878),
        surface: DarkGlassPalette.lightBgBottom,
        surfaceContainer: Colors.white,
        surfaceContainerHigh: const Color(0xFFF0F5FF),
        onSurface: const Color(0xFF101833),
        onSurfaceVariant: const Color(0xFF56638A),
        outlineVariant: DarkGlassPalette.lightBorder,
        secondaryContainer: const Color(0xFFE0F4FF),
        onSecondaryContainer: const Color(0xFF093A57),
        primaryContainer: const Color(0xFFECE9FF),
        onPrimaryContainer: const Color(0xFF27187E),
      );

  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.light,
    colorScheme: scheme,
    fontFamily: fontFamily,
  );

  return _finishGlassTheme(
    base,
    dark: false,
    scaffoldBg: DarkGlassPalette.lightBgBottom,
    navBg: const Color(0xF2FFFFFF),
    menuBg: Colors.white,
    borderColor: DarkGlassPalette.lightBorder,
    inputFill: const Color(0xCCFFFFFF),
    textMuted: const Color(0xFF637096),
  );
}

ThemeData buildChristmasGlassTheme([String? fontFamily]) {
  const bgBottom = Color(0xFF071112);
  const card = Color(0xFF102421);
  const border = Color(0xFF1F423B);
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF10B981),
    brightness: Brightness.dark,
  ).copyWith(
    primary: const Color(0xFF34D399),
    secondary: const Color(0xFFFF4D6D),
    tertiary: const Color(0xFFFBBF24),
    surface: bgBottom,
    surfaceContainer: card,
    surfaceContainerHigh: const Color(0xFF17312D),
    surfaceContainerHighest: const Color(0xFF1E3E38),
    onSurface: Colors.white,
    onSurfaceVariant: const Color(0xFFB5CEC8),
    outline: border,
    outlineVariant: border,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: fontFamily,
  );
  return _finishGlassTheme(
    base,
    dark: true,
    scaffoldBg: bgBottom,
    navBg: const Color(0xEA081513),
    menuBg: card,
    borderColor: border,
    inputFill: Colors.white.withValues(alpha: 0.06),
    textMuted: const Color(0xFFB5CEC8),
  );
}

ThemeData buildHalloweenGlassTheme([String? fontFamily]) {
  const bgBottom = Color(0xFF0D0716);
  const card = Color(0xFF1C102B);
  const border = Color(0xFF372254);
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFFFF7A18),
    brightness: Brightness.dark,
  ).copyWith(
    primary: const Color(0xFFFF8C2B),
    secondary: const Color(0xFFC084FC),
    tertiary: const Color(0xFFA3E635),
    surface: bgBottom,
    surfaceContainer: card,
    surfaceContainerHigh: const Color(0xFF26173A),
    surfaceContainerHighest: const Color(0xFF311E49),
    onSurface: Colors.white,
    onSurfaceVariant: const Color(0xFFCBB8DE),
    outline: border,
    outlineVariant: border,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: scheme,
    fontFamily: fontFamily,
  );
  return _finishGlassTheme(
    base,
    dark: true,
    scaffoldBg: bgBottom,
    navBg: const Color(0xEC0E0817),
    menuBg: card,
    borderColor: border,
    inputFill: Colors.white.withValues(alpha: 0.06),
    textMuted: const Color(0xFFCBB8DE),
  );
}

/// Propagates the active [AppVisualTheme] into backdrops cleanly.
class OmnixThemeScope extends InheritedWidget {
  const OmnixThemeScope({
    super.key,
    required this.visualTheme,
    required super.child,
  });

  final AppVisualTheme visualTheme;

  static AppVisualTheme of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<OmnixThemeScope>()?.visualTheme ??
      AppVisualTheme.midnight;

  @override
  bool updateShouldNotify(covariant OmnixThemeScope oldWidget) =>
      oldWidget.visualTheme != visualTheme;
}

/// Clean, low-contrast page background that adapts to Midnight, Light, Christmas, and Halloween.
class IceDragonBackdrop extends StatelessWidget {
  const IceDragonBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final visual = OmnixThemeScope.of(context);
    final colors = switch (visual) {
      AppVisualTheme.christmas => const [Color(0xFF0A1E1A), Color(0xFF1A0B14), Color(0xFF071112)],
      AppVisualTheme.halloween => const [Color(0xFF1B0D2E), Color(0xFF23110B), Color(0xFF0D0716)],
      _ => dark
          ? const [DarkGlassPalette.bgTop, DarkGlassPalette.bgBottom]
          : const [DarkGlassPalette.lightBgTop, DarkGlassPalette.lightBgBottom],
    };

    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: colors.last,
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: colors,
            ),
          ),
        ),
        if (visual == AppVisualTheme.christmas) ...[
          Positioned(
            top: -50,
            right: -40,
            child: IgnorePointer(
              child: Container(
                width: 190,
                height: 190,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFF34D399).withValues(alpha: 0.16),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 40,
            left: -50,
            child: IgnorePointer(
              child: Container(
                width: 210,
                height: 210,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFFF4D6D).withValues(alpha: 0.14),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ] else if (visual == AppVisualTheme.halloween) ...[
          Positioned(
            top: -50,
            left: -40,
            child: IgnorePointer(
              child: Container(
                width: 210,
                height: 210,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFFF7A18).withValues(alpha: 0.18),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            bottom: 30,
            right: -40,
            child: IgnorePointer(
              child: Container(
                width: 190,
                height: 190,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      const Color(0xFFC084FC).withValues(alpha: 0.16),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        child,
      ],
    );
  }
}

/// Content card with a restrained border and one-level elevation.
class GlassCard extends StatelessWidget {
  const GlassCard({
    super.key,
    required this.child,
    this.onTap,
    this.padding = const EdgeInsets.all(14),
    this.radius = 16,
    this.borderColor,
    this.fillColor,
    this.accentColor,
    this.dark = true,
  });

  final Widget child;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;
  final double radius;
  final Color? borderColor;
  final Color? fillColor;
  final Color? accentColor;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final bg = fillColor ??
        (dark ? DarkGlassPalette.glassFill : DarkGlassPalette.lightCard);
    final border =
        borderColor ??
        (accentColor != null
            ? accentColor!.withValues(alpha: dark ? 0.44 : 0.35)
            : (dark
                  ? DarkGlassPalette.glassBorder
                  : DarkGlassPalette.lightBorder));

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: bg,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: dark ? 0.16 : 0.06),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radius),
          side: BorderSide(color: border, width: 1.1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}
