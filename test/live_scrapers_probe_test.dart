/// Live canary for every registered stream scraper.
///
/// Opt-in: `flutter test test/live_scrapers_probe_test.dart --dart-define=LIVE_SCRAPER_TESTS=true`
///
/// Runs each scraper once against a known title and prints a table of
/// `id · count · first url host`. This is the only way to tell a *broken*
/// source (dead endpoint / changed payload) from a *dead title* — a source
/// that answers for Oblivion but not for an obscure film is fine; one that
/// answers for nothing is broken.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/data/source_settings.dart';

void main() {
  const enabled = bool.fromEnvironment('LIVE_SCRAPER_TESTS');
  test('live scraper probe', () async {
    if (!enabled) {
      // ignore: avoid_print
      print('skipped: pass --dart-define=LIVE_SCRAPER_TESTS=true');
      return;
    }
    // Default: Oblivion (2013): tmdb 75612 / tt0493464 — the title the user saw
    // a troll clip on. Override with --dart-define=PROBE_TMDB=603
    // --dart-define=PROBE_IMDB=tt0133093 --dart-define=PROBE_TYPE=movie.
    const tmdbId = int.fromEnvironment('PROBE_TMDB', defaultValue: 75612);
    const imdbId = String.fromEnvironment(
      'PROBE_IMDB',
      defaultValue: 'tt0493464',
    );
    const type = String.fromEnvironment('PROBE_TYPE', defaultValue: 'movie');
    final request = ScrapeRequest(
      tmdbId: tmdbId,
      type: type,
      imdbId: imdbId,
    );
    final results = await Future.wait(
      kScraperFactories.entries.map((entry) async {
        final started = DateTime.now();
        String status;
        var count = 0;
        var sample = '';
        try {
          final found = await entry.value().scrape(request).timeout(
                const Duration(seconds: 25),
              );
          count = found.length;
          sample = found.isEmpty ? '' : _host(found.first.url);
          status = found.isEmpty ? 'EMPTY' : 'OK';
        } catch (e) {
          status = 'FAIL ${e.runtimeType}';
        }
        final ms = DateTime.now().difference(started).inMilliseconds;
        return '${entry.key.padRight(14)} ${status.padRight(12)} '
            'n=${'$count'.padRight(3)} ${'${ms}ms'.padRight(8)} $sample';
      }),
    );
    results.sort();
    // ignore: avoid_print
    print('\n=== live scrapers (Oblivion 75612) ===\n${results.join('\n')}\n');
    // This test asserts nothing about the network; it is a probe.
  }, timeout: const Timeout(Duration(minutes: 3)));
}

String _host(String url) {
  try {
    return Uri.parse(url).host;
  } catch (_) {
    return url.length > 40 ? url.substring(0, 40) : url;
  }
}
