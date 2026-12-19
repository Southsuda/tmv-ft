/// Form factor — the single source of truth for "is this a TV?".
///
/// Deliberately pure Dart (no `dart:io`, no platform channels) so the whole
/// decision table is unit-testable: `test/tv_platform_test.dart` pins every
/// branch. The platform half lives in `services/tv_channel.dart`.
///
/// Why not `hasSystemFeature(FEATURE_TOUCHSCREEN)`? Because the Google TV
/// system image (API 36) **advertises a touchscreen** — measured with
/// `pm list features` on `Television_1080p`. Detection has to come from
/// `UiModeManager` / `FEATURE_LEANBACK` / `FEATURE_TELEVISION`.
library;

enum FormFactor { phone, tv }

/// `android.content.res.Configuration.UI_MODE_TYPE_TELEVISION`.
///
/// Hardcoded rather than imported so this file stays platform-free; the value
/// has been 4 since API 1 and is part of the public SDK.
const int kUiModeTypeTelevision = 4;

/// What the platform said about itself, before any override is applied.
class TvSignals {
  const TvSignals({
    this.uiModeType = 0,
    this.hasLeanback = false,
    this.hasTelevision = false,
  });

  /// `Configuration.uiMode & UI_MODE_TYPE_MASK` (0 = undefined).
  final int uiModeType;

  /// `PackageManager.FEATURE_LEANBACK` — set by Android TV / Google TV images.
  final bool hasLeanback;

  /// `PackageManager.FEATURE_TELEVISION` — set by TV form factors (incl. boxes).
  final bool hasTelevision;

  /// Used when the channel is missing (unit tests, desktop, an old APK).
  static const TvSignals unknown = TvSignals();

  @override
  String toString() =>
      'TvSignals(uiModeType: $uiModeType, leanback: $hasLeanback, '
      'television: $hasTelevision)';
}

/// Decides the form factor from the three platform answers, with the
/// `--dart-define=TV_UI=true|false` override winning over everything.
///
/// TV wins on *any* positive signal rather than requiring all of them: real
/// boxes are inconsistent (some report `uiMode`, some only leanback, cheap
/// sticks sometimes only the television feature), and a false positive costs a
/// keyboard-navigable layout while a false negative makes the app unusable
/// with a remote.
FormFactor resolveFormFactor({
  required bool? override,
  required int uiModeType,
  required bool hasLeanback,
  required bool hasTelevision,
}) {
  if (override != null) return override ? FormFactor.tv : FormFactor.phone;
  if (uiModeType == kUiModeTypeTelevision) return FormFactor.tv;
  if (hasLeanback || hasTelevision) return FormFactor.tv;
  return FormFactor.phone;
}

extension FormFactorX on FormFactor {
  bool get isTv => this == FormFactor.tv;
  bool get isPhone => this == FormFactor.phone;

  /// Stable, greppable name for logcat evidence: `form factor: tv`.
  String get label => this == FormFactor.tv ? 'tv' : 'phone';
}
