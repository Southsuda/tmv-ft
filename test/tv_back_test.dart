import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/tv_back.dart';

/// The BACK ladder from §5.2 of the TV plan, pinned as a table. The order is the
/// whole point: a dialog outranks an overlay, an overlay outranks a route pop,
/// and Home is the only screen that may ask to exit.
void main() {
  group('resolveTvBack', () {
    test('dialog wins over everything — BACK dismisses the dialog only', () {
      expect(
        resolveTvBack(
            dialogOpen: true, osdVisible: true, canPop: true, atHome: true),
        TvBackAction.dismissDialog,
      );
    });

    test('an open OSD closes before the player is left', () {
      expect(
        resolveTvBack(osdVisible: true, canPop: true),
        TvBackAction.closeOverlay,
      );
    });

    test('a pushed route pops (player → details, details → home)', () {
      expect(resolveTvBack(canPop: true), TvBackAction.popRoute);
    });

    test('a top-level tab that is not Home goes Home', () {
      expect(resolveTvBack(canPop: false, atHome: false), TvBackAction.goHome);
    });

    test('Home with nothing to pop asks before exiting', () {
      expect(resolveTvBack(canPop: false, atHome: true), TvBackAction.confirmExit);
    });

    test('the default call is "exit confirm" only at Home', () {
      // A deep link that is the root of the stack must never trap the user.
      expect(resolveTvBack(atHome: true), TvBackAction.confirmExit);
      expect(resolveTvBack(atHome: false), TvBackAction.goHome);
    });

    test('wire names are the ones logcat evidence greps for', () {
      expect(TvBackAction.closeOverlay.wire, 'close-overlay');
      expect(TvBackAction.dismissDialog.wire, 'dismiss-dialog');
      expect(TvBackAction.popRoute.wire, 'pop-route');
      expect(TvBackAction.goHome.wire, 'go-home');
      expect(TvBackAction.confirmExit.wire, 'confirm-exit');
    });
  });
}
