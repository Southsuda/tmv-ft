import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/tv_platform.dart';

/// The form-factor decision table. This is the one place `isTv` comes from, so
/// every branch is pinned here — a regression means the phone build silently
/// gets the TV shell (or the reverse).
void main() {
  group('resolveFormFactor', () {
    test('a plain phone (no signals) is a phone', () {
      expect(
        resolveFormFactor(
            override: null,
            uiModeType: 0,
            hasLeanback: false,
            hasTelevision: false),
        FormFactor.phone,
      );
    });

    test('UI_MODE_TYPE_TELEVISION wins on its own', () {
      expect(
        resolveFormFactor(
            override: null,
            uiModeType: kUiModeTypeTelevision,
            hasLeanback: false,
            hasTelevision: false),
        FormFactor.tv,
      );
    });

    test('leanback alone is enough (some boxes report no uiMode)', () {
      expect(
        resolveFormFactor(
            override: null,
            uiModeType: 0,
            hasLeanback: true,
            hasTelevision: false),
        FormFactor.tv,
      );
    });

    test('the television feature alone is enough (cheap sticks)', () {
      expect(
        resolveFormFactor(
            override: null,
            uiModeType: 0,
            hasLeanback: false,
            hasTelevision: true),
        FormFactor.tv,
      );
    });

    test('other uiMode types (car, desk, appliance) stay phones', () {
      for (final mode in [2, 3, 5, 6, 7]) {
        expect(
          resolveFormFactor(
              override: null,
              uiModeType: mode,
              hasLeanback: false,
              hasTelevision: false),
          FormFactor.phone,
          reason: 'uiModeType $mode is not a television',
        );
      }
    });

    test('override true forces TV even with no platform signal', () {
      expect(
        resolveFormFactor(
            override: true,
            uiModeType: 0,
            hasLeanback: false,
            hasTelevision: false),
        FormFactor.tv,
      );
    });

    test('override false forces phone even on a real TV', () {
      expect(
        resolveFormFactor(
            override: false,
            uiModeType: kUiModeTypeTelevision,
            hasLeanback: true,
            hasTelevision: true),
        FormFactor.phone,
      );
    });

    test('TvSignals.unknown is inert', () {
      const s = TvSignals.unknown;
      expect(
        resolveFormFactor(
            override: null,
            uiModeType: s.uiModeType,
            hasLeanback: s.hasLeanback,
            hasTelevision: s.hasTelevision),
        FormFactor.phone,
      );
    });
  });

  group('FormFactorX', () {
    test('isTv/isPhone/label', () {
      expect(FormFactor.tv.isTv, isTrue);
      expect(FormFactor.tv.isPhone, isFalse);
      expect(FormFactor.phone.isTv, isFalse);
      expect(FormFactor.phone.isPhone, isTrue);
      // The label is what logcat evidence greps for.
      expect(FormFactor.tv.label, 'tv');
      expect(FormFactor.phone.label, 'phone');
    });
  });
}
