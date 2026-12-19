/// YaStream — a Stremio-shaped JSON endpoint, no cipher.
///
/// ```text
/// GET https://yastream.tamthai.de/stream/movie/tmdb:{tmdb}.json
/// GET https://yastream.tamthai.de/stream/series/tmdb:{tmdb}:{s}:{e}.json
///     → {"streams":[{"url","name"}]}
/// ```
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class YastreamScraper implements StreamScraper {
  YastreamScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://yastream.tamthai.de';

  @override
  String get id => 'yastream';

  @override
  String get label => 'YaStream';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final path = request.isTv
          ? '/stream/series/tmdb:${request.tmdbId}:${request.season ?? 1}:'
              '${request.episode ?? 1}.json'
          : '/stream/movie/tmdb:${request.tmdbId}.json';
      final data = await fetchDynamic(_dio, '$_base$path');
      return parseYastreamAnswer(data);
    } catch (e) {
      log('scraper yastream: $e');
      return const [];
    }
  }
}

/// Pure parser for the `{"streams":[…]}` answer.
List<ScrapedSource> parseYastreamAnswer(dynamic data) {
  final streams = dig(data, ['streams']);
  if (streams is! List) return const [];
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final item in streams) {
    if (item is! Map) continue;
    final url = item['url'];
    if (url is! String || !url.startsWith('http') || !seen.add(url)) continue;
    final name = '${item['name'] ?? ''}'.replaceAll('\n', ' ').trim();
    out.add(ScrapedSource(
      provider: 'YaStream · ${name.isEmpty ? 'Server' : name}',
      title: 'Auto',
      url: url,
    ));
  }
  return out;
}
