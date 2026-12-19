/// Refcounted owner of the app's screen orientation + system-bar mode.
///
/// Why a refcount and not a per-screen enter/exit pair: a player swap
/// (`NativeSourceGate` → `DirectPlayerScreen`, native → embed fallback,
/// source switch) is a `pushReplacement`, and Flutter builds the **incoming**
/// route's `initState` before the **outgoing** route's `dispose`. Two
/// independent writers therefore interleave as
///
///     new screen: landscape   (applied)
///     old screen: portrait    (applied ~300 ms later)  ← last write wins
///
/// which is the reported "goes landscape for a second, then back to vertical".
/// Counting holders removes the second write entirely: while any player is
/// alive the orientation is landscape and nothing else touches it.
///
/// Pure policy, no `dart:io`; the platform half is swappable so the counting
/// rules are unit-tested without a binding (`test/screen_orientation_test.dart`).
library;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Applies the platform state. Swapped in tests.
typedef FullscreenApplier = Future<void> Function({
  required bool fullscreen,
  required bool tv,
});

class ScreenOrientation {
  ScreenOrientation._();

  static final ScreenOrientation instance = ScreenOrientation._();

  int _holders = 0;
  bool _tv = false;
  FullscreenApplier _apply = _platformApply;

  /// How many players currently own the orientation. Diagnostics only.
  int get holders => _holders;

  /// A player opened. The first holder enters landscape + hides the bars; a
  /// later one (a handoff) is a no-op, because the outgoing screen still owns
  /// the state and the incoming one wants exactly the same thing.
  Future<void> acquire({required bool tv}) async {
    _holders++;
    if (_holders > 1) return;
    _tv = tv;
    await _apply(fullscreen: true, tv: _tv);
  }

  /// A player closed. Only the last one out restores the resting state.
  Future<void> release() async {
    if (_holders == 0) return; // double release: never steal another screen's
    _holders--;
    if (_holders > 0) return;
    await _apply(fullscreen: false, tv: _tv);
  }

  static Future<void> _platformApply({
    required bool fullscreen,
    required bool tv,
  }) async {
    if (fullscreen) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      return;
    }
    // A TV never rotates; restoring "portrait" there would letterbox the whole
    // UI into the middle third of the panel (handoff §28).
    await SystemChrome.setPreferredOrientations(
      tv
          ? const [
              DeviceOrientation.landscapeLeft,
              DeviceOrientation.landscapeRight,
            ]
          : const [DeviceOrientation.portraitUp],
    );
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  }

  /// Test seam: install a fake applier and start from a clean count.
  @visibleForTesting
  void debugReset({FullscreenApplier? applier}) {
    _apply = applier ?? _platformApply;
    _holders = 0;
    _tv = false;
  }
}
