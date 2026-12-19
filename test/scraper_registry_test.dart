import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

class _FakeScraper implements StreamScraper {
  _FakeScraper(
    this.id,
    this.result, {
    this.delay = Duration.zero,
    this.throws = false,
  });

  @override
  final String id;

  final List<ScrapedSource> result;
  final Duration delay;
  final bool throws;

  @override
  String get label => id;

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    if (throws) throw StateError('boom');
    return result;
  }
}

ScrapedSource _src(String provider, String url, String title) =>
    ScrapedSource(provider: provider, title: title, url: url);

void main() {
  const request = ScrapeRequest(tmdbId: 603, type: 'movie');

  test(
    'returns before the slow providers when the batch is good enough',
    () async {
      final registry = ScraperRegistry([
        _FakeScraper('fast-a', [_src('a', 'https://x/a', 'Film 1080p')]),
        _FakeScraper('fast-b', [_src('b', 'https://x/b', 'Film 2160p')]),
        // Would add 3 s of "Finding streams" for a row the pick would not use.
        _FakeScraper('slow', [
          _src('slow', 'https://x/slow', 'Film 1080p'),
        ], delay: const Duration(seconds: 3)),
      ]);

      final clock = Stopwatch()..start();
      final merged = await registry.scrapeAll(
        request,
        earlyGrace: const Duration(milliseconds: 50),
        minCandidates: 2,
        requireHeight: 1080,
      );
      clock.stop();
      expect(merged.length, 2);
      expect(
        clock.elapsedMilliseconds,
        lessThan(2000),
        reason: 'the slow provider must not hold up a usable batch',
      );
    },
  );

  test('a late provider is delivered through onLate, not dropped', () async {
    List<ScrapedSource>? late;
    final registry = ScraperRegistry([
      _FakeScraper('fast', [_src('a', 'https://x/a', 'Film 1080p')]),
      _FakeScraper('slow', [
        _src('movy', 'https://x/movy', 'Film 2160p'),
      ], delay: const Duration(milliseconds: 400)),
    ]);
    final first = await registry.scrapeAll(
      request,
      earlyGrace: const Duration(milliseconds: 20),
      minCandidates: 1,
      requireHeight: 1080,
      onLate: (all) => late = all,
    );
    expect(first.length, 1, reason: 'the early batch starts playback');
    await Future<void>.delayed(const Duration(milliseconds: 600));
    expect(late, isNotNull, reason: 'the slow 4K row must still arrive');
    expect(late!.map((s) => s.url), contains('https://x/movy'));
  });

  test('waits for everyone when nothing tall enough has arrived', () async {
    final registry = ScraperRegistry([
      _FakeScraper('low', [_src('a', 'https://x/a', 'Film 480p')]),
      _FakeScraper('tall', [
        _src('b', 'https://x/b', 'Film 1080p'),
      ], delay: const Duration(milliseconds: 300)),
    ]);
    final merged = await registry.scrapeAll(
      request,
      earlyGrace: const Duration(milliseconds: 10),
      minCandidates: 1,
      requireHeight: 1080,
    );
    expect(merged.length, 2, reason: 'the 1080p row must make the cut');
  });

  test('merges providers and dedupes by url', () async {
    final registry = ScraperRegistry([
      _FakeScraper('a', [_src('a', 'https://x/1', 'A 1080p')]),
      _FakeScraper('b', [
        _src('b', 'https://x/1', 'A again 1080p'),
        _src('b', 'https://x/2', 'B 720p'),
      ]),
    ]);

    final merged = await registry.scrapeAll(request);
    expect(merged.map((s) => s.url), ['https://x/1', 'https://x/2']);
  });

  test('one failing provider does not take the others down', () async {
    final registry = ScraperRegistry([
      _FakeScraper('dead', const [], throws: true),
      _FakeScraper('alive', [_src('alive', 'https://x/1', 'A 1080p')]),
    ]);

    final merged = await registry.scrapeAll(request);
    expect(merged, hasLength(1));
  });

  test('a slow provider is dropped at the timeout', () async {
    final registry = ScraperRegistry([
      _FakeScraper('slow', [
        _src('slow', 'https://x/slow', 'S 1080p'),
      ], delay: const Duration(seconds: 5)),
      _FakeScraper('fast', [_src('fast', 'https://x/fast', 'F 1080p')]),
    ], timeout: const Duration(milliseconds: 150));

    final merged = await registry.scrapeAll(request);
    expect(merged.map((s) => s.url), ['https://x/fast']);
  });

  test('rank applies the same gates as the resolver', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank([
      _src(
        '111477',
        'https://x/small',
        'Movie.1999.1080p.BluRay.H264.mp4 [a11 2.6 GB]',
      ),
      _src(
        '111477',
        'https://x/huge',
        'Movie.1999.UHD.BluRay.2160p.HEVC.REMUX.mkv [a11 52.9 GB]',
      ),
    ], options: const RankOptions(maxSizeGb: 12, maxHeight: 1080));

    expect(ranked, hasLength(1));
    expect(ranked.single.stream.url, 'https://x/small');
    expect(ranked.single.stream.title, contains('111477'));
  });

  group('instant top-source start', () {
    test(
      'first top-10 provider with a tall row completes immediately',
      () async {
        List<ScrapedSource>? late;
        var instantCalls = 0;
        final registry = ScraperRegistry([
          _FakeScraper('cinejoy', [
            _src('cinejoy', 'https://x/cj', 'Film 1080p'),
          ], delay: const Duration(milliseconds: 60)),
          _FakeScraper('slow', [
            _src('slow', 'https://x/slow', 'Film 2160p'),
          ], delay: const Duration(seconds: 1)),
        ]);
        final clock = Stopwatch()..start();
        final first = await registry.scrapeAll(
          request,
          timeout: const Duration(seconds: 5),
          earlyGrace: const Duration(seconds: 10),
          minCandidates: 99,
          requireHeight: 720,
          instantSourceIds: const {'cinejoy'},
          onInstant: () => instantCalls++,
          onLate: (all) => late = all,
        );
        clock.stop();
        expect(first.map((s) => s.url), ['https://x/cj']);
        expect(instantCalls, 1);
        expect(
          clock.elapsedMilliseconds,
          lessThan(500),
          reason: 'top-source completion must not wait for the slow provider',
        );
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        expect(late, isNotNull, reason: 'stragglers still arrive via onLate');
        expect(
          late!.map((s) => s.url),
          containsAll(['https://x/cj', 'https://x/slow']),
        );
      },
    );

    test(
      'a non-top provider finishing first does not trigger instant',
      () async {
        var instantCalls = 0;
        final registry = ScraperRegistry([
          _FakeScraper('slow', [_src('slow', 'https://x/slow', 'Film 1080p')]),
          _FakeScraper('cinejoy', [
            _src('cinejoy', 'https://x/cj', 'Film 1080p'),
          ], delay: const Duration(milliseconds: 350)),
        ]);
        final clock = Stopwatch()..start();
        final merged = await registry.scrapeAll(
          request,
          timeout: const Duration(seconds: 5),
          requireHeight: 720,
          instantSourceIds: const {'cinejoy'},
          onInstant: () => instantCalls++,
        );
        clock.stop();
        expect(
          merged.map((s) => s.url),
          containsAll(['https://x/slow', 'https://x/cj']),
        );
        expect(
          instantCalls,
          1,
          reason: 'instant fires when the top source lands, not before',
        );
        expect(clock.elapsedMilliseconds, greaterThanOrEqualTo(300));
      },
    );

    test('a top source with only a low row does not trigger instant', () async {
      var instantCalls = 0;
      final registry = ScraperRegistry([
        _FakeScraper('cinejoy', [_src('cinejoy', 'https://x/cj', 'Film 480p')]),
        _FakeScraper('other', [
          _src('other', 'https://x/o', 'Film 1080p'),
        ], delay: const Duration(milliseconds: 300)),
      ]);
      final merged = await registry.scrapeAll(
        request,
        timeout: const Duration(seconds: 5),
        requireHeight: 720,
        instantSourceIds: const {'cinejoy'},
        onInstant: () => instantCalls++,
      );
      expect(instantCalls, 0);
      expect(
        merged.length,
        2,
        reason: 'normal completion still collects everyone',
      );
    });

    test('aggregate rows qualify by their stamped provider id', () async {
      final registry = ScraperRegistry([
        _FakeScraper('embed', [
          ScrapedSource(
            provider: 'Movy',
            title: 'Film 1080p',
            url: 'https://x/movy',
            scraperId: 'movy',
          ),
        ]),
        _FakeScraper('slow', [
          _src('slow', 'https://x/slow', 'Film 1080p'),
        ], delay: const Duration(seconds: 1)),
      ]);
      var instantCalls = 0;
      final first = await registry.scrapeAll(
        request,
        timeout: const Duration(seconds: 5),
        requireHeight: 720,
        instantSourceIds: const {'movy'},
        onInstant: () => instantCalls++,
      );
      expect(first.map((s) => s.url), ['https://x/movy']);
      expect(instantCalls, 1);
    });
  });
}
