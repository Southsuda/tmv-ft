import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/movy_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

/// Prints the URLs Movy returns for one title, so their playback headers can be
/// probed with curl. Opt-in: --dart-define=LIVE_SCRAPER_TESTS=true
void main() {
  const enabled = bool.fromEnvironment('LIVE_SCRAPER_TESTS');
  test('movy urls', () async {
    if (!enabled) return;
    final found = await MovyScraper().scrape(const ScrapeRequest(
      tmdbId: 603,
      type: 'movie',
    ));
    for (final s in found) {
      // ignore: avoid_print
      print('MOVY ${s.provider} | ${s.title} | ${s.url}');
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
