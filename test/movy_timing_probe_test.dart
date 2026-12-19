/// Times each stage of the Movy scrape so the slow part is measured, not guessed.
///
/// `flutter test test/movy_timing_probe_test.dart --dart-define=LIVE_SCRAPER_TESTS=true`
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/movy_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

void main() {
  test('movy stage timings', () async {
    const enabled = bool.fromEnvironment('LIVE_SCRAPER_TESTS');
    if (!enabled) {
      // ignore: avoid_print
      print('skipped');
      return;
    }
    final clock = Stopwatch()..start();
    final found = await MovyScraper().scrape(
      const ScrapeRequest(tmdbId: 603, type: 'movie'),
    );
    clock.stop();
    // ignore: avoid_print
    print('TOTAL ${clock.elapsedMilliseconds}ms for ${found.length} stream(s)');
    for (final s in found) {
      // ignore: avoid_print
      print('  ${s.title} -> ${s.url.substring(0, 60)}');
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
