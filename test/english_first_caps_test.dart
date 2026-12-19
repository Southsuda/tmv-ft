import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

ScrapedSource src(String provider, String title, String url) =>
    ScrapedSource(provider: provider, title: title, url: url);

class _FakeScraper implements StreamScraper {
  _FakeScraper(this.id, this.list);
  @override
  final String id;
  final List<ScrapedSource> list;
  @override
  String get label => id;
  @override
  bool get needsImdb => false;
  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async => list;
}

void main() {
  group('englishRankOf', () {
    test('explicit English → 0, neutral → 1, non-English → 2', () {
      expect(
        ScraperRegistry.englishRankOf('Cinemaos · Alpha - English (English)'),
        0,
      );
      expect(ScraperRegistry.englishRankOf('4K', 'https://x/file.mp4'), 1);
      expect(
        ScraperRegistry.englishRankOf('Cinemaos · Beta - Hindi (Hindi)'),
        2,
      );
      expect(ScraperRegistry.englishRankOf('1080p Tamil'), 2);
      expect(ScraperRegistry.englishRankOf('1080p Kannada'), 2);
      expect(ScraperRegistry.englishRankOf('1080p Spanish'), 2);
      expect(
        ScraperRegistry.englishRankOf('English Dubbed'),
        0,
      ); // explicit English present
    });

    test('checks title + url', () {
      expect(
        ScraperRegistry.englishRankOf(
          '1080p',
          'https://cdn/x/The_Matrix_Hindi/index.m3u8',
        ),
        2,
      );
      expect(
        ScraperRegistry.englishRankOf(
          '1080p English',
          'https://cdn/x/Hindi/index.m3u8',
        ),
        0,
      );
    });

    test('isNonEnglish exposes the dubbed check', () {
      expect(ScraperRegistry.isNonEnglish('Movie Hindi'), isTrue);
      expect(ScraperRegistry.isNonEnglish('Movie English'), isFalse);
    });
  });

  group('rank orders English first across quality', () {
    test('explicit English > neutral > dubbed, quality inside tiers', () {
      final registry = ScraperRegistry(const []);
      final ranked = registry.rank([
        src('P', '1080p Hindi', 'https://x/hindi.mp4'),
        src('P', '720p English', 'https://x/eng720.mp4'),
        src('P', '1080p', 'https://x/neutral1080.mp4'),
        src('P', '1080p English', 'https://x/eng1080.mp4'),
        src('P', '4K Tamil', 'https://x/tamil.mp4'),
        src('P', '720p', 'https://x/neutral720.mp4'),
      ], options: const RankOptions());
      final urls = ranked.map((c) => c.stream.url).toList();
      expect(urls.take(2).toSet(), {
        'https://x/eng1080.mp4',
        'https://x/eng720.mp4',
      }, reason: 'English first (4K rules aside, English tier leads)');
      expect(urls[0], 'https://x/eng1080.mp4');
      expect(
        urls.indexOf('https://x/eng720.mp4') <
            urls.indexOf('https://x/hindi.mp4'),
        isTrue,
      );
      expect(
        urls.indexOf('https://x/neutral1080.mp4') <
            urls.indexOf('https://x/hindi.mp4'),
        isTrue,
      );
      expect(
        urls.indexOf('https://x/hindi.mp4') <
                urls.indexOf('https://x/tamil.mp4') ||
            urls.indexOf('https://x/tamil.mp4') >
                urls.indexOf('https://x/hindi.mp4'),
        isTrue,
      );
    });

    test('existing dub tests still hold', () {
      final registry = ScraperRegistry(const []);
      final ranked = registry.rank([
        src('T', '1080p · Hindi', 'https://cdn/x/The_Matrix_Hindi/index.m3u8'),
        src('T', '1080p · English', 'https://cdn/x/The_Matrix/index.m3u8'),
      ], options: const RankOptions());
      expect(ranked.first.stream.url, contains('The_Matrix/index.m3u8'));
      expect(ranked.last.stream.url, contains('The_Matrix_Hindi'));
    });
  });

  group('canonical provider order (embed fetch list)', () {
    const order = [
      'cinejoy',
      'framex',
      'movy',
      'mapple',
      'cinemaarmy',
      'cinemaos',
      'threeyedraven',
    ];
    test('cinejoy/movy/cinemaos sort ahead of threeyedraven', () {
      expect(
        ScraperRegistry.compareCanonical('cinejoy', 'threeyedraven', order),
        lessThan(0),
      );
      expect(
        ScraperRegistry.compareCanonical('movy', 'threeyedraven', order),
        lessThan(0),
      );
      expect(
        ScraperRegistry.compareCanonical('cinemaos', 'threeyedraven', order),
        lessThan(0),
      );
      expect(
        ScraperRegistry.compareCanonical('threeyedraven', 'cinejoy', order),
        greaterThan(0),
      );
    });

    test('unknown ids sort last, stably by name', () {
      expect(ScraperRegistry.canonicalIndexOf('nope', order), order.length);
      expect(
        ScraperRegistry.compareCanonical('zzz', 'aaa', order),
        greaterThan(0),
      );
      expect(
        ScraperRegistry.compareCanonical('', 'cinejoy', order),
        greaterThan(0),
      );
    });

    test(
      'rank() puts fetch-order scrapers ahead of higher-score late ones',
      () {
        final registry = ScraperRegistry(const [], fetchOrder: order);
        final ranked = registry.rank([
          ScrapedSource(
            provider: '3EyedRaven',
            title: '2160p',
            url: 'https://x/raven.mp4',
            scraperId: 'threeyedraven',
          ),
          ScrapedSource(
            provider: '111477',
            title: '2160p REMUX',
            url: 'https://x/111477.mp4',
            scraperId: '111477',
          ),
          ScrapedSource(
            provider: 'Cinejoy Light',
            title: '1080p',
            url: 'https://x/cinejoy.mp4',
            scraperId: 'cinejoy',
          ),
          ScrapedSource(
            provider: 'Movy',
            title: '1080p',
            url: 'https://x/movy.mp4',
            scraperId: 'movy',
          ),
          ScrapedSource(
            provider: 'Cinemaos · Alpha - English',
            title: '4K',
            url: 'https://x/cinemaos.mp4',
            scraperId: 'cinemaos',
          ),
        ], options: const RankOptions());
        final ids = ranked.map((c) => c.scraperId).toList();
        expect(ids.first, 'cinejoy');
        expect(ids.indexOf('movy'), lessThan(ids.indexOf('cinemaos')));
        expect(ids.indexOf('cinemaos'), lessThan(ids.indexOf('threeyedraven')));
        // 111477 is absent from this truncated order list, so it sorts last.
        expect(ids.last, '111477');
        expect(
          ids.indexOf('111477'),
          greaterThan(ids.indexOf('threeyedraven')),
        );
      },
    );

    test('sorting provider sections yields fetch order', () {
      final ids = ['threeyedraven', 'cinemaos', 'movy', 'cinejoy', 'framex']
        ..sort((a, b) => ScraperRegistry.compareCanonical(a, b, order));
      expect(ids, ['cinejoy', 'framex', 'movy', 'cinemaos', 'threeyedraven']);
    });
  });

  group('per-source caps', () {
    final many = [
      for (var i = 0; i < 50; i++) src('P', '1080p', 'https://x/$i.mp4'),
    ];

    test('default scrapers keep first 3', () async {
      final reg = ScraperRegistry([
        _FakeScraper('other', many),
      ], timeout: const Duration(seconds: 5));
      final out = await reg.scrapeAll(
        const ScrapeRequest(tmdbId: 1, type: 'movie'),
      );
      expect(out.length, 3);
    });

    test('movy keeps first 8', () async {
      final reg = ScraperRegistry([
        _FakeScraper('movy', many),
      ], timeout: const Duration(seconds: 5));
      final out = await reg.scrapeAll(
        const ScrapeRequest(tmdbId: 1, type: 'movie'),
      );
      expect(out.length, 8);
    });

    test(
      'cinemaos is not truncated to 3; all servers can reach pool',
      () async {
        final reg = ScraperRegistry([
          _FakeScraper('cinemaos', many),
        ], timeout: const Duration(seconds: 5));
        final out = await reg.scrapeAll(
          const ScrapeRequest(tmdbId: 1, type: 'movie'),
        );
        expect(out.length, 50);
      },
    );

    test('registry stamps scraperId on merged rows', () async {
      final reg = ScraperRegistry([
        _FakeScraper('cinejoy', many),
      ], timeout: const Duration(seconds: 5));
      final out = await reg.scrapeAll(
        const ScrapeRequest(tmdbId: 1, type: 'movie'),
      );
      expect(out.every((s) => s.scraperId == 'cinejoy'), isTrue);
    });

    test('explicit perSourceCap overrides per-id', () async {
      final reg = ScraperRegistry([
        _FakeScraper('cinemaos', many),
      ], timeout: const Duration(seconds: 5));
      final out = await reg.scrapeAll(
        const ScrapeRequest(tmdbId: 1, type: 'movie'),
        perSourceCap: 4,
      );
      expect(out.length, 4);
    });
  });
}
