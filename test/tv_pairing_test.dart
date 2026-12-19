import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/pairing_service.dart';

/// The pairing code is read off a television and typed on a phone, so its shape
/// is a UX contract, not an implementation detail: six characters, and none of
/// the pairs that get misread at a distance (0/O, 1/I).
void main() {
  group('PairingService.newCode', () {
    test('is six characters', () {
      expect(PairingService.newCode().length, 6);
    });

    test('uses only characters that survive being read aloud', () {
      const allowed = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
      for (var i = 0; i < 50; i++) {
        final code = PairingService.newCode();
        for (final ch in code.split('')) {
          expect(allowed.contains(ch), isTrue, reason: '$ch in $code');
        }
      }
    });

    test('never contains 0, O, 1 or I', () {
      for (var i = 0; i < 200; i++) {
        final code = PairingService.newCode();
        expect(code.contains('0'), isFalse);
        expect(code.contains('O'), isFalse);
        expect(code.contains('1'), isFalse);
        expect(code.contains('I'), isFalse);
      }
    });

    test('is uppercase', () {
      for (var i = 0; i < 50; i++) {
        final code = PairingService.newCode();
        expect(code, code.toUpperCase());
      }
    });

    test('does not repeat across a burst of codes', () {
      final seen = <String>{};
      for (var i = 0; i < 200; i++) {
        seen.add(PairingService.newCode());
      }
      // 32^6 is ~1e9, so 200 draws colliding would mean the source is not random.
      expect(seen.length, 200);
    });
  });
}
