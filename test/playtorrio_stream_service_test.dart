import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/scrapers/playtorrio_stream_service.dart';

/// Live PlayTorrio against the real host — **opt-in only**.
///
/// These two tests assert that a real stream comes back from
/// `api.wecollege.net`, which makes them a test of a third party rather than of
/// this repo. On 2026-10-26 that host started answering the seed endpoint with
/// `403 / text-html / "Attention Required"` from Cloudflare (`Server:
/// cloudflare`, `CF-RAY: …-SIN`), so the suite went red for a reason unrelated to
/// the code — and the same block meant no streams could be produced at runtime
/// either.
///
/// The parse path is covered deterministically in
/// `playtorrio_stream_service_fixtures_test.dart`. This file answers the other
/// question — "is the provider alive right now?" — and is skipped unless asked
/// for:
///
/// ```bash
/// flutter test test/playtorrio_stream_service_test.dart \
///     --dart-define=LIVE_SCRAPER_TESTS=true
/// ```
const bool kLiveScrapers = bool.fromEnvironment('LIVE_SCRAPER_TESTS');

void main() {
  group('live PlayTorrio (opt-in)', () {
    test('resolves a real stream for The Shawshank Redemption', () async {
      final streams = await PlayTorrioStreamService().resolve(
        tmdbId: 278,
        title: 'The Shawshank Redemption',
        year: '1994',
        mediaType: 'movie',
      );

      expect(streams, isNotEmpty,
          reason: 'nothing came back from the live host: it is blocked or down,'
              ' which is not the same as this code being broken');
      expect(streams.first.url, contains('.m3u8'));
      expect(streams.first.headers['Referer'], contains('videasy.to'));
    });

    test('resolves a real stream for a Breaking Bad episode', () async {
      final streams = await PlayTorrioStreamService().resolve(
        tmdbId: 1396,
        title: 'Breaking Bad',
        year: '2008',
        mediaType: 'tv',
        season: 1,
        episode: 1,
      );

      expect(streams, isNotEmpty,
          reason: 'nothing came back from the live host: it is blocked or down,'
              ' which is not the same as this code being broken');
      expect(streams.first.url, contains('.m3u8'));
    });
  }, skip: kLiveScrapers
      ? false
      : 'live network — run with --dart-define=LIVE_SCRAPER_TESTS=true');
}
