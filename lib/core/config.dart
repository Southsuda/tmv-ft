/// Ported configuration. Mirrors android/app/build.gradle.kts + reference/config.js.
///
/// The TMDB token is supplied at build time via `--dart-define=TMDB_TOKEN=...`
/// or `--dart-define-from-file=dart_defines.json` (gitignored).
library;

class AppConfig {
  static const String tmdbToken = String.fromEnvironment('TMDB_TOKEN');

  static const String tmdbBaseUrl = 'https://api.themoviedb.org/3/';
  static const String tmdbImageW1280 = 'https://image.tmdb.org/t/p/w1280';
  static const String tmdbImageW780 = 'https://image.tmdb.org/t/p/w780';
  static const String tmdbImageW500 = 'https://image.tmdb.org/t/p/w500';
  static const String tmdbImageW342 = 'https://image.tmdb.org/t/p/w342';
  static const String tmdbImageW300 = 'https://image.tmdb.org/t/p/w300';
  static const String tmdbImageW185 = 'https://image.tmdb.org/t/p/w185';
  static const String tmdbImageBase = tmdbImageW500;
  static const String tmdbImageOriginal = 'https://image.tmdb.org/t/p/original';

  /// Debug aid: launch straight into a route, e.g.
  ///   flutter run --dart-define=START_ROUTE=/player/27205/movie
  static const String startRoute =
      String.fromEnvironment('START_ROUTE', defaultValue: '/home');

  /// Runs the P1 catalog self-check on launch (see `lib/dev/p1_selftest.dart`).
  static const bool p1SelfTest =
      String.fromEnvironment('P1_SELFTEST') == 'true';

  /// Route args for the discover screen, as separate defines because a
  /// `?type=…&sort=…` query in START_ROUTE is mangled by `flutter.bat` on
  /// Windows (cmd.exe treats `&` as a command separator).
  ///   --dart-define=START_ROUTE=/discover --dart-define=DISCOVER_TYPE=tv
  static const String discoverType = String.fromEnvironment('DISCOVER_TYPE');
  static const String discoverSort = String.fromEnvironment('DISCOVER_SORT');
  static const String discoverGenre = String.fromEnvironment('DISCOVER_GENRE');

  /// Same trick for the search screen: `--dart-define=SEARCH_QUERY=batman`.
  static const String searchQuery = String.fromEnvironment('SEARCH_QUERY');

  /// Forces the form factor for emulator runs and screenshots:
  ///   --dart-define=TV_UI=true   (or `false` to prove the phone layout on a TV)
  ///
  /// Empty means "ask the platform" (`services/tv_channel.dart`).
  static const String tvUiDefine = String.fromEnvironment('TV_UI');

  static bool? get tvUiOverride =>
      tvUiDefine.isEmpty ? null : tvUiDefine.trim() == 'true';

  static String poster(String? path) =>
      path == null || path.isEmpty ? '' : '$tmdbImageW342$path';

  /// Backdrop uses w1280 for sharp 1080p/mobile playback while saving 80% bandwidth over raw original.
  static String backdrop(String? path) =>
      path == null || path.isEmpty ? '' : '$tmdbImageW1280$path';

  static String profile(String? path) =>
      path == null || path.isEmpty ? '' : '$tmdbImageW185$path';

  /// TMDB /w500 preserves the aspect ratio and alpha transparency of wordmark PNGs
  /// while preventing downloading giant uncompressed multi-megabyte originals.
  static String logo(String? path) =>
      path == null || path.isEmpty ? '' : '$tmdbImageW500$path';
}

/// Logs frames that miss the 60 Hz budget (16.7 ms) while moving around the UI.
///
/// `dumpsys gfxinfo` cannot see this app: Flutter draws on its own surface, so
/// the platform's HWUI counters report `Total frames rendered: 0`. Frame timings
/// come from the Flutter engine instead, which is what `--profile` shows in
/// DevTools — this define puts the same numbers in logcat for evidence runs.
const bool kFrameStats = bool.fromEnvironment('TV_FRAME_STATS');
