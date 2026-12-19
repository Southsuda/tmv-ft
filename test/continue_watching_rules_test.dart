/// Tests for the continue-watching / resume rules ported from
/// `MovieRepository.getContinueWatching` and `PlayerViewModel.init`.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/repo/continue_watching_rules.dart';

void main() {
  group('keepInContinueWatching', () {
    test('movie below 95% stays in the row', () {
      expect(
        keepInContinueWatching(mediaType: 'movie', progressMs: 60000, durationMs: 120000),
        isTrue,
      );
    });

    test('movie exactly at 95% stays (Kotlin uses <=)', () {
      expect(
        keepInContinueWatching(mediaType: 'movie', progressMs: 95000, durationMs: 100000),
        isTrue,
      );
    });

    test('movie past 95% drops out', () {
      expect(
        keepInContinueWatching(mediaType: 'movie', progressMs: 96000, durationMs: 100000),
        isFalse,
      );
    });

    test('movie with no duration is always kept', () {
      expect(
        keepInContinueWatching(mediaType: 'movie', progressMs: 999999, durationMs: 0),
        isTrue,
      );
    });

    test('tv is always kept, even past 95%', () {
      expect(
        keepInContinueWatching(mediaType: 'tv', progressMs: 990000, durationMs: 1000000),
        isTrue,
      );
    });
  });

  group('shouldOfferResume', () {
    test('ignores anything at or below 30 s', () {
      expect(shouldOfferResume(0), isFalse);
      expect(shouldOfferResume(30000), isFalse);
      expect(shouldOfferResume(29999), isFalse);
    });

    test('offers resume past 30 s', () {
      expect(shouldOfferResume(30001), isTrue);
      expect(shouldOfferResume(300000), isTrue);
    });
  });
}
