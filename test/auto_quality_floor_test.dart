import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

/// Auto quality policy: 1080p first, 720p tolerated, anything below 720p only
/// as a last resort — but every row stays in the list so the viewer can pick a
/// low-bitrate stream on purpose (weak connection, data cap, broken player).
void main() {
  ScrapedSource src(String title, String url) =>
      ScrapedSource(provider: 'Test', title: title, url: url);

  test('1080p leads, then 720p, then the sub-720p last resort', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank(
      [
        src('480p', 'https://cdn/a/480.m3u8'),
        src('720p', 'https://cdn/a/720.m3u8'),
        src('1080p', 'https://cdn/a/1080.m3u8'),
      ],
      options: const RankOptions(),
    );
    expect(ranked.length, 3, reason: 'low rows must never be dropped');
    expect(ranked[0].info.height, 1080);
    expect(ranked[1].info.height, 720);
    expect(ranked[2].info.height, 480);
  });

  test('an untagged adaptive master counts as top tier', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank(
      [
        src('720p', 'https://cdn/a/720.m3u8'),
        src('Adaptive HLS', 'https://cdn/a/master.m3u8'),
      ],
      options: const RankOptions(),
    );
    expect(ranked.first.stream.url, contains('master.m3u8'));
  });

  test('a dub at 1080p still loses to English 720p only inside its tier', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank(
      [
        src('1080p · Hindi', 'https://cdn/x/The_Matrix_Hindi/index.m3u8'),
        src('720p · English', 'https://cdn/x/The_Matrix/720.m3u8'),
      ],
      options: const RankOptions(),
    );
    // Language partitions first (the English stream leads), and the dub is
    // kept at the end rather than removed.
    expect(ranked.first.stream.url, contains('The_Matrix/720.m3u8'));
    expect(ranked.length, 2);
  });
}
