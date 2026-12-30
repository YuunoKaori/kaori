import 'package:flutter/material.dart';

import '../shared/widgets/sao_labels.dart';
import '../shared/widgets/sao_panel.dart';

/// Centralized app theme — SAO interface style.
///
/// Sharp corners everywhere (2–4px maximum, never the bubbly Material
/// radii), deep-navy surfaces with cyan edges, and a clearly visible focus
/// ring for TV/D-pad navigation. The scaffold background stays transparent
/// so the static decorated background painted behind the Navigator shows
/// through on every route.
ThemeData buildAppTheme({
  Color accent = SaoColors.cyan,
  Brightness brightness = Brightness.dark,
}) {
  final scheme = ColorScheme.fromSeed(
    seedColor: accent,
    brightness: brightness,
  );
  final baseText = brightness == Brightness.dark
      ? ThemeData.dark().textTheme
      : ThemeData.light().textTheme;

  const sharp2 = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(2)),
  );
  // Game-menu panels: diagonal cuts instead of plain rectangles.
  const chamferButton = ChamferBorder(tr: 9, bl: 7);
  const chamferDialog = ChamferBorder(tr: 18, bl: 14);

  return ThemeData(
    colorScheme: scheme,
    brightness: brightness,
    useMaterial3: true,
    // Professional type system: Inter for body text, Rajdhani (techy,
    // SAO-like condensed sans) for titles and buttons.
    fontFamily: 'Inter',
    fontFamilyFallback: const ['Rajdhani'],
    // Transparent: the decorated background behind the Navigator shows
    // through on every page.
    scaffoldBackgroundColor: Colors.transparent,
    // Visible focus for TV D-pad navigation.
    focusColor: scheme.primary.withValues(alpha: 0.35),
    hoverColor: scheme.primary.withValues(alpha: 0.10),
    splashColor: scheme.primary.withValues(alpha: 0.16),
    highlightColor: scheme.primary.withValues(alpha: 0.10),
    cardTheme: CardThemeData(
      margin: EdgeInsets.zero,
      shape: ChamferBorder(
        tr: 10,
        bl: 8,
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.55)),
      ),
      clipBehavior: Clip.antiAlias,
    ),
    dialogTheme: const DialogThemeData(
      shape: chamferDialog,
      backgroundColor: Color(0xFF0D1428),
      titleTextStyle: TextStyle(color: Colors.white, fontSize: 18),
      contentTextStyle: TextStyle(color: Color(0xFFB0B8CC), fontSize: 14),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(4)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      // Dark navy bars (the default inverseSurface renders near-white
      // in the dark scheme and looks broken over the video).
      backgroundColor: Color(0xFF131B33),
      contentTextStyle: TextStyle(color: Colors.white),
      actionTextColor: Color(0xFF00E5FF),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(2)),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        shape: chamferButton,
        side: WidgetStateBorderSide.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide.none,
        ),
        textStyle: const TextStyle(
          fontFamily: 'Rajdhani',
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: chamferButton,
        side: WidgetStateBorderSide.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide.none,
        ),
        textStyle: const TextStyle(
          fontFamily: 'Rajdhani',
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        shape: chamferButton,
        side: WidgetStateBorderSide.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide(color: scheme.outlineVariant),
        ),
        textStyle: const TextStyle(
          fontFamily: 'Rajdhani',
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: chamferButton,
        side: WidgetStateBorderSide.resolveWith(
          (states) => states.contains(WidgetState.focused)
              ? BorderSide(color: scheme.primary, width: 2)
              : BorderSide.none,
        ),
        textStyle: const TextStyle(
          fontFamily: 'Rajdhani',
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(shape: sharp2),
    ),
    chipTheme: ChipThemeData(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(2),
        side: BorderSide(color: scheme.outlineVariant),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(2),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(2),
        borderSide: BorderSide(color: scheme.outlineVariant),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(2),
        borderSide: BorderSide(color: scheme.primary, width: 2),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      height: 64,
      indicatorColor: scheme.primary.withValues(alpha: 0.28),
      indicatorShape: sharp2,
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
        ),
      ),
    ),
    navigationRailTheme: NavigationRailThemeData(
      selectedIconTheme: IconThemeData(color: scheme.primary),
      selectedLabelTextStyle: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w700,
        color: scheme.onSurface,
      ),
      indicatorColor: scheme.primary.withValues(alpha: 0.28),
      indicatorShape: sharp2,
      labelType: NavigationRailLabelType.all,
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: scheme.onSurface,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    dividerTheme: DividerThemeData(
      color: scheme.outlineVariant.withValues(alpha: 0.5),
      thickness: 1,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(sharp2)),
    ),
    // Slightly larger tap targets on desktop/TV, but denser than before so
    // detail/catalog screens fit more content per screen.
    visualDensity: VisualDensity.compact,
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    ),
    // Bigger base text: the app targets desktop / TV screens, where the
    // Material defaults (14px body) read too small.
    textTheme: baseText.copyWith(
      bodyLarge: const TextStyle(fontSize: 17, height: 1.4),
      bodyMedium: const TextStyle(fontSize: 15, height: 1.45),
      bodySmall: const TextStyle(fontSize: 13, height: 1.35),
      labelLarge: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
      titleLarge: const TextStyle(
        fontFamily: 'Rajdhani',
        fontSize: 24,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
      ),
      titleMedium: const TextStyle(
        fontFamily: 'Rajdhani',
        fontSize: 19,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
      titleSmall: const TextStyle(
        fontFamily: 'Rajdhani',
        fontSize: 16,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.3,
      ),
      headlineSmall: const TextStyle(
        fontFamily: 'Rajdhani',
        fontSize: 27,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
      ),
      headlineMedium: const TextStyle(
        fontFamily: 'Rajdhani',
        fontSize: 32,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
      ),
    ),
  );
}

/// Re-exported so call sites can use the sharp shape without importing
/// theme internals.
const RoundedRectangleBorder saoSharpShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(2)),
);
