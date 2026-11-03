import 'package:flutter/material.dart';

import '../models/song.dart';

const fallbackSeed = Color(0xFF9D6BFF);

/// Sonda's identity colour: every dark surface is tinted with it.
const sondaPurple = Color(0xFF3B1E6E);

DynamicSchemeVariant variantFor(SongStyle style) => switch (style) {
  SongStyle.vibrante => DynamicSchemeVariant.vibrant,
  SongStyle.expresivo => DynamicSchemeVariant.expressive,
  SongStyle.suave => DynamicSchemeVariant.tonalSpot,
  SongStyle.neon => DynamicSchemeVariant.fidelity,
  SongStyle.monocromo => DynamicSchemeVariant.monochrome,
};

final Map<String, ColorScheme> _cache = {};

ColorScheme schemeFor({
  required Color seed,
  required SongStyle style,
  required Brightness brightness,
}) {
  final key = '${seed.toARGB32()}-${style.name}-${brightness.name}';
  return _cache.putIfAbsent(key, () {
    var scheme = ColorScheme.fromSeed(
      seedColor: seed,
      brightness: brightness,
      dynamicSchemeVariant: variantFor(style),
    );
    if (brightness == Brightness.dark && style != SongStyle.neon) {
      Color tint(Color c, double amount) =>
          Color.alphaBlend(sondaPurple.withValues(alpha: amount), c);
      scheme = scheme.copyWith(
        surface: tint(const Color(0xFF0E0A16), 0.35),
        surfaceContainerLowest: tint(const Color(0xFF07050C), 0.3),
        surfaceContainerLow: tint(const Color(0xFF14101E), 0.35),
        surfaceContainer: tint(const Color(0xFF1A1526), 0.35),
        surfaceContainerHigh: tint(const Color(0xFF221C30), 0.35),
        surfaceContainerHighest: tint(const Color(0xFF2B2439), 0.35),
      );
    }
    if (style == SongStyle.neon && brightness == Brightness.dark) {
      // Deep black background with glowing accents.
      scheme = scheme.copyWith(
        surface: const Color(0xFF07070A),
        surfaceContainerLowest: const Color(0xFF040406),
        surfaceContainerLow: const Color(0xFF0D0D12),
        surfaceContainer: const Color(0xFF121219),
        surfaceContainerHigh: const Color(0xFF181822),
        surfaceContainerHighest: const Color(0xFF20202C),
        primary: seed,
      );
    }
    return scheme;
  });
}

ThemeData buildTheme(ColorScheme scheme) {
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    brightness: scheme.brightness,
    // Pages are see-through: the app's background (the playing video or
    // the colour lights, see AppBackdrop) is painted once below them all.
    scaffoldBackgroundColor: Colors.transparent,
    // Slide and fade, so the page that leaves fades out instead of showing
    // through the transparent one that arrives.
    pageTransitionsTheme: PageTransitionsTheme(
      builders: {
        for (final p in TargetPlatform.values)
          p: const FadeForwardsPageTransitionsBuilder(),
      },
    ),
    splashFactory: InkSparkle.splashFactory,
    visualDensity: VisualDensity.standard,
  );
  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      headlineMedium: base.textTheme.headlineMedium?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.5,
      ),
      headlineSmall: base.textTheme.headlineSmall?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.3,
      ),
      titleLarge: base.textTheme.titleLarge?.copyWith(
        fontWeight: FontWeight.w700,
      ),
      titleMedium: base.textTheme.titleMedium?.copyWith(
        fontWeight: FontWeight.w600,
      ),
    ),
    appBarTheme: AppBarTheme(
      // Clear over the background; solid once the page scrolls under it.
      backgroundColor: WidgetStateColor.resolveWith(
        (states) => states.contains(WidgetState.scrolledUnder)
            ? scheme.surfaceContainer.withValues(alpha: 0.94)
            : Colors.transparent,
      ),
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: scheme.surfaceContainer,
      indicatorColor: scheme.primaryContainer,
      height: 68,
      labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: scheme.primary,
      inactiveTrackColor: scheme.onSurface.withValues(alpha: 0.15),
      thumbColor: scheme.primary,
      overlayShape: SliderComponentShape.noOverlay,
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
    ),
    listTileTheme: const ListTileThemeData(
      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 2),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: scheme.surfaceContainerLow,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.6),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: BorderSide.none,
      ),
    ),
  );
}

String formatDuration(Duration d) {
  final h = d.inHours;
  final m = d.inMinutes.remainder(60);
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return h > 0 ? '$h:${m.toString().padLeft(2, '0')}:$s' : '$m:$s';
}
