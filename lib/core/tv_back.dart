/// The BACK ladder — one table, implemented once, unit tested.
///
/// The plan (§5.2) calls for exactly this: `OSD open → close OSD` →
/// `dialog open → dismiss` → `player → details` → `tab → home` →
/// `home → exit confirm`. Encoding it as a pure function means the order can be
/// asserted in `test/tv_back_test.dart` instead of being reconstructed from
/// taps on a television.
library;

enum TvBackAction {
  /// An OSD/overlay is up: hide it, stay on the screen.
  closeOverlay,

  /// A dialog is up: dismiss it (equivalent to the barrier / Cancel button).
  dismissDialog,

  /// There is a route to pop: player → details, details → home, …
  popRoute,

  /// On a top-level tab that is not Home: go Home.
  goHome,

  /// At Home with nothing to pop: ask before leaving the app.
  confirmExit,
}

/// Resolves what BACK should do, most-local first.
///
/// [canPop] is the router's answer (`GoRouter.of(context).canPop()`), so a deep
/// link that is the root of the stack correctly skips to the next rule instead
/// of trapping the user — the failure mode the compliance checklist forbids.
TvBackAction resolveTvBack({
  bool dialogOpen = false,
  bool osdVisible = false,
  bool canPop = false,
  bool atHome = false,
}) {
  if (dialogOpen) return TvBackAction.dismissDialog;
  if (osdVisible) return TvBackAction.closeOverlay;
  if (canPop) return TvBackAction.popRoute;
  if (!atHome) return TvBackAction.goHome;
  return TvBackAction.confirmExit;
}

extension TvBackActionX on TvBackAction {
  /// Greppable name for logcat evidence: `tv back: <action>`.
  String get wire => switch (this) {
        TvBackAction.closeOverlay => 'close-overlay',
        TvBackAction.dismissDialog => 'dismiss-dialog',
        TvBackAction.popRoute => 'pop-route',
        TvBackAction.goHome => 'go-home',
        TvBackAction.confirmExit => 'confirm-exit',
      };
}
