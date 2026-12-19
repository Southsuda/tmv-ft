import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

/// The Matrix fell back to a Hindi dub while English sources sat in the same
/// list: the ranking had no notion of language. English must lead, and a dub
/// must stay in the list — it is still a working stream.
void main() {
  ScrapedSource src(String title, String url) =>
      ScrapedSource(provider: 'Test', title: title, url: url);

  test('rank puts an English release ahead of a dub', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank(
      [
        src('1080p · Hindi', 'https://cdn/x/The_Matrix_Hindi/index.m3u8'),
        src('1080p · English', 'https://cdn/x/The_Matrix/index.m3u8'),
      ],
      options: const RankOptions(),
    );
    expect(ranked.length, 2, reason: 'a dub must never be dropped');
    expect(ranked.first.stream.url, contains('The_Matrix/index.m3u8'));
    expect(ranked.last.stream.url, contains('The_Matrix_Hindi'));
  });

  test('a dub tag in the provider label also demotes', () {
    final registry = ScraperRegistry(const []);
    final ranked = registry.rank(
      [
        src('1080p · Tamil dubbed', 'https://cdn/a/index.m3u8'),
        src('1080p', 'https://cdn/b/index.m3u8'),
      ],
      options: const RankOptions(),
    );
    expect(ranked.first.stream.url, contains('/b/'));
  });
}
