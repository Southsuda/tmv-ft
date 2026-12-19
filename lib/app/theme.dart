/// Visual language ported from `ui/theme/Color.kt` + `Theme.kt` + `Type.kt`
/// (dark surfaces, red E50914 accent, Outfit typography).
library;

import 'package:flutter/material.dart';

import '../shared/motion.dart';

// Palette measured from the reference (docs/netflix-reference/NETFLIX_UI_REFERENCE.md):
// pure-black base, neutral greys, one red. The nav pill keeps its own dark tone.
const kBackgroundDark = Color(0xFF000000);
const kBackgroundCard = Color(0xFF1C1C1C);
const kBackgroundCardHover = Color(0xFF262626);
const kPrimaryAccent = Color(0xFFE50914);
const kPrimaryHover = Color(0xFFF6121D);
const kTextMain = Color(0xFFFFFFFF);
const kTextMuted = Color(0xFFB3B3B3);
const kTextVeryMuted = Color(0xFF8C8C8C);
const kGlassBorder = Color(0x1AFFFFFF);
const kGreenMatch = Color(0xFF22C55E);
const kNavBackground = Color(0xFF121214);
const kDivider = Color(0xFF333333);
const kChipFill = Color(0xFF2A2A2A);

// Radius scale: 4–6 dp for artwork, 12 for sheets, 28 for the pill nav.
const double kRadiusCard = 6;
const double kRadiusSheet = 12;
const double kRadiusPill = 28;

ThemeData buildTheme() {
  final base = ThemeData.dark(useMaterial3: true);
  // SF Pro Display everywhere: Apple's optical size for 20 sp and up, chosen
  // here as the app's single family so titles and UI share one voice.
  final text = base.textTheme.apply(
    fontFamily: 'SFProDisplay',
    bodyColor: kTextMain,
    displayColor: kTextMain,
  );

  return base.copyWith(
    scaffoldBackgroundColor: kBackgroundDark,
    colorScheme: base.colorScheme.copyWith(
      primary: kPrimaryAccent,
      secondary: kPrimaryAccent,
      surface: kBackgroundCard,
      onPrimary: Colors.white,
      onSurface: kTextMain,
    ),
    textTheme: text.apply(bodyColor: kTextMain, displayColor: kTextMain),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      foregroundColor: kTextMain,
    ),
    progressIndicatorTheme:
        const ProgressIndicatorThemeData(color: kPrimaryAccent),
    snackBarTheme: const SnackBarThemeData(backgroundColor: kBackgroundCard),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: CinematicPageTransitionsBuilder(),
        TargetPlatform.iOS: CinematicPageTransitionsBuilder(),
        TargetPlatform.windows: CinematicPageTransitionsBuilder(),
        TargetPlatform.linux: CinematicPageTransitionsBuilder(),
        TargetPlatform.macOS: CinematicPageTransitionsBuilder(),
      },
    ),
  );
}

/// Fluid, cinematic transition for page routes:
/// A subtle scale (0.96 -> 1.0) paired with an ease-in-out fade and slight vertical lift.
/// Feels modern and tactile across movie details, settings, and player sheets.
class CinematicPageTransitionsBuilder extends PageTransitionsBuilder {
  const CinematicPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    if (AppMotion.isReduced(context)) return child;
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.fastEaseInToSlowEaseOut,
      reverseCurve: Curves.easeInCubic,
    );

    final secondaryCurved = CurvedAnimation(
      parent: secondaryAnimation,
      curve: Curves.fastEaseInToSlowEaseOut,
      reverseCurve: Curves.easeInCubic,
    );

    // Incoming page: scale from 0.96 -> 1.0, fade 0 -> 1, slide up 3%
    final incoming = FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0.0, 0.03),
          end: Offset.zero,
        ).animate(curved),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
          child: child,
        ),
      ),
    );

    // Outgoing page (when covered by a new route): subtle scale down to 0.96 and dim
    return FadeTransition(
      opacity: Tween<double>(begin: 1.0, end: 0.85).animate(secondaryCurved),
      child: ScaleTransition(
        scale: Tween<double>(begin: 1.0, end: 0.96).animate(secondaryCurved),
        child: incoming,
      ),
    );
  }
}

