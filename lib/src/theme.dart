import 'dart:io';

import 'package:flutter/material.dart';
import 'ui_settings.dart';

/// Design tokens and ThemeData matching CCS Sleep Studio's clean light clinical theme.
class CcsTheme {
  /// Resolve legacy explicit widget colours by their role. Scientific painters
  /// retain their fixed colours and white canvas through ScientificPlotSurface.
  static T resolve<T extends Color?>(
    T value, {
    bool background = false,
    bool border = false,
  }) {
    if (value == null || value.a == 0) return value;
    final color = (value.toARGB32() & 0x00FFFFFF) == 0x003B6EA5
        ? UiSettings.instance.accent.withValues(alpha: value.a)
        : value;
    if (!UiSettings.instance.isDark) return color as T;
    final hsl = HSLColor.fromColor(color);
    Color result;
    if (border) {
      result = const Color(0xFF64748B).withValues(alpha: color.a);
    } else if (background) {
      result =
          color.computeLuminance() > .45 ||
              (hsl.saturation < .18 && color.computeLuminance() > .04)
          ? (hsl.saturation < .15
                ? const Color(0xFF182332)
                : hsl
                      .withLightness(.18)
                      .withSaturation(hsl.saturation.clamp(0, .4))
                      .toColor())
          : color;
      var adjusted = HSLColor.fromColor(result);
      for (var i = 0; i < 20 && result.computeLuminance() > .13; i++) {
        adjusted = adjusted.withLightness(
          (adjusted.lightness - .025).clamp(0, 1),
        );
        result = adjusted.toColor();
      }
      result = result.withValues(alpha: color.a);
    } else {
      const darkSurface = Color(0xFF182332);
      result = color;
      if ((color.toARGB32() & 0x00FFFFFF) == 0x00FFFFFF) {
        result = Colors.white;
      } else if (hsl.saturation < .18 ||
          const {
            0xFF1E293B,
            0xFF475569,
            0xFF64748B,
            0xFF0F172A,
            0xFF334155,
            0xFF111827,
            0xFF6B7280,
          }.contains(color.toARGB32())) {
        result =
            const {
              0xFF475569,
              0xFF64748B,
              0xFF6B7280,
            }.contains(color.toARGB32())
            ? const Color(0xFFB6C2D2)
            : const Color(0xFFE2E8F0);
      }
      var adjusted = HSLColor.fromColor(result);
      for (var i = 0; i < 30; i++) {
        final contrast =
            (result.computeLuminance() + .05) /
            (darkSurface.computeLuminance() + .05);
        if (contrast >= 4.5) break;
        adjusted = adjusted.withLightness(
          (adjusted.lightness + .025).clamp(0, 1),
        );
        result = adjusted.toColor();
      }
      result = result.withValues(alpha: color.a.clamp(.85, 1));
    }
    if (value is MaterialColor) {
      return MaterialColor(result.toARGB32(), {
            for (final shade in [
              50,
              100,
              200,
              300,
              400,
              500,
              600,
              700,
              800,
              900,
            ])
              shade: resolve<Color>(
                value[shade]!,
                background: background,
                border: border,
              ),
          })
          as T;
    }
    if (value is MaterialAccentColor) {
      return MaterialAccentColor(result.toARGB32(), {
            for (final shade in [100, 200, 400, 700])
              shade: resolve<Color>(
                value[shade]!,
                background: background,
                border: border,
              ),
          })
          as T;
    }
    return result as T;
  }

  static const Color bg = Color(0xFFF8F9FB);
  static const Color surface = Color(0xFFFFFFFF);
  static const Color panel = Color(0xFFF0F4F8);
  static const Color panelAlt = Color(0xFFE2E8F0);
  static const Color border = Color(0xFFCBD5E1);
  static const Color borderSubtle = Color(0xFFE2E8F0);

  static const Color text = Color(0xFF1E293B);
  static const Color textSecondary = Color(0xFF475569);
  static const Color textMuted = Color(0xFF64748B);

  static const Color accentBlue = Color(0xFF3B6EA5);
  static const Color accentBrightBlue = Color(0xFF1E88E5);
  static const Color accentGreen = Color(0xFF16A34A);
  static const Color accentAmber = Color(0xFFD97706);
  static const Color accentPurple = Color(0xFF6D28D9);
  static const Color accentPink = Color(0xFFDB2777);
  static const Color accentCyan = Color(0xFF0284C7);
  static const Color accentRed = Color(0xFFDC2626);
}

/// Scientific canvases use the same legible light presentation in every UI theme.
class ScientificPlotSurface extends StatelessWidget {
  const ScientificPlotSurface({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Theme(
    data: ThemeData(
      useMaterial3: true,
      brightness: Brightness.light,
      fontFamily: 'DejaVuSans',
    ),
    child: ColoredBox(
      color: Colors.white,
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Colors.black),
        child: ListenableBuilder(
          listenable: UiSettings.instance,
          builder: (context, child) => KeyedSubtree(
            key: ValueKey(UiSettings.instance.smoothScalpMaps),
            child: child!,
          ),
          child: child,
        ),
      ),
    ),
  );
}

/// Compatibility entry point; follows the selected light/dark/system setting.
ThemeData buildCcsLightTheme({Color? accent}) {
  accent ??= UiSettings.instance.accent;
  if (UiSettings.instance.isDark) {
    final scheme = ColorScheme.fromSeed(
      seedColor: accent,
      brightness: Brightness.dark,
      surface: const Color(0xFF182332),
    );
    return ThemeData(
      useMaterial3: true,
      brightness: Brightness.dark,
      colorScheme: scheme,
      scaffoldBackgroundColor: const Color(0xFF0F172A),
      fontFamily: Platform.isMacOS ? '.AppleSystemUIFont' : null,
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: const Color(0xFF111C2B),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(6)),
      ),
      dividerColor: const Color(0xFF64748B),
      popupMenuTheme: const PopupMenuThemeData(color: Color(0xFF182332)),
      dataTableTheme: DataTableThemeData(
        headingTextStyle: TextStyle(
          color: scheme.onSurface,
          fontWeight: FontWeight.w600,
        ),
        dataTextStyle: TextStyle(color: scheme.onSurface),
      ),
    );
  }
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: Brightness.light,
    surface: CcsTheme.surface,
  );
  return ThemeData(
    colorScheme: scheme,
    scaffoldBackgroundColor: CcsTheme.bg,
    cardColor: CcsTheme.surface,
    canvasColor: CcsTheme.surface,
    dialogTheme: DialogThemeData(
      backgroundColor: CcsTheme.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: CcsTheme.border),
      ),
    ),
    cardTheme: CardThemeData(
      color: CcsTheme.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(10),
        side: const BorderSide(color: CcsTheme.borderSubtle),
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: CcsTheme.panel,
      foregroundColor: CcsTheme.text,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
    ),
    dividerTheme: const DividerThemeData(color: CcsTheme.border, thickness: 1),
    useMaterial3: true,
    fontFamily: Platform.isMacOS ? '.AppleSystemUIFont' : null,
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderSide: const BorderSide(color: CcsTheme.border),
        borderRadius: BorderRadius.circular(6),
      ),
      enabledBorder: OutlineInputBorder(
        borderSide: const BorderSide(color: CcsTheme.border),
        borderRadius: BorderRadius.circular(6),
      ),
      focusedBorder: OutlineInputBorder(
        borderSide: BorderSide(color: accent, width: 1.5),
        borderRadius: BorderRadius.circular(6),
      ),
      labelStyle: const TextStyle(color: CcsTheme.textMuted),
      hintStyle: const TextStyle(color: CcsTheme.textMuted),
      isDense: true,
      filled: true,
      fillColor: CcsTheme.surface,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? accent : Colors.transparent,
      ),
      side: const BorderSide(color: CcsTheme.textMuted, width: 1.5),
      checkColor: WidgetStateProperty.all(Colors.white),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: CcsTheme.panel,
      selectedColor: accent.withValues(alpha: 0.14),
      side: const BorderSide(color: CcsTheme.border),
      labelStyle: const TextStyle(color: CcsTheme.text, fontSize: 12),
      secondaryLabelStyle: const TextStyle(color: CcsTheme.text, fontSize: 12),
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : CcsTheme.text,
        ),
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) =>
              states.contains(WidgetState.selected) ? accent : CcsTheme.surface,
        ),
        side: WidgetStateProperty.all(const BorderSide(color: CcsTheme.border)),
      ),
    ),
    expansionTileTheme: const ExpansionTileThemeData(
      textColor: CcsTheme.text,
      collapsedTextColor: CcsTheme.text,
      iconColor: CcsTheme.textSecondary,
      collapsedIconColor: CcsTheme.textSecondary,
    ),
    dataTableTheme: const DataTableThemeData(
      headingTextStyle: TextStyle(
        color: CcsTheme.text,
        fontWeight: FontWeight.w600,
        fontSize: 12,
      ),
      dataTextStyle: TextStyle(color: CcsTheme.text, fontSize: 12),
    ),
    popupMenuTheme: const PopupMenuThemeData(
      color: CcsTheme.surface,
      surfaceTintColor: Colors.transparent,
    ),
  );
}
