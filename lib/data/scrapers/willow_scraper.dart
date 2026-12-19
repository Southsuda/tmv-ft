/// Willow — one JSON answer, then one per extra source.
///
/// ```text
/// GET https://willowmovies.com/api/stream?id={tmdb}&type=movie
/// GET https://willowmovies.com/api/stream?id={tmdb}&type=tv&s={s}&e={e}
///     → {"source":{"id","name"},"sources":[{"id","name"}],
///         "qualities":[{"url","quality","type"}],"src"?}
/// GET …&source={id}  (for every extra source id, concurrently)
/// ```
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class WillowScraper implements StreamScraper {
  WillowScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://willowmovies.com';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

  static const _headers = {
    'User-Agent': _ua,
    'Referer': '$_base/',
    'Origin': _base,
    'Accept': 'application/json, text/plain, */*',
  };

  static const _playbackHeaders = {
    'User-Agent': _ua,
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'willow';

  @override
  String get label => 'Willow';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final query = request.isTv
          ? 'id=${request.tmdbId}&type=tv&s=${request.season ?? 1}'
              '&e=${request.episode ?? 1}'
          : 'id=${request.tmdbId}&type=movie';
      final initial = await fetchDynamic(_dio, '$_base/api/stream?$query',
          headers: _headers);
      if (initial == null) return const [];
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final s in parseWillowAnswer(initial)) {
        if (seen.add(s.url)) out.add(s);
      }
      final current = dig(initial, ['source', 'id']);
      final extra = (dig(initial, ['sources']) is List
              ? (dig(initial, ['sources']) as List)
              : const [])
          .where((s) =>
              s is Map &&
              truthy(dig(s, ['id'])) &&
              dig(s, ['id']) != current)
          .toList();
      if (extra.isNotEmpty) {
        final results = await Future.wait(extra.map((src) async {
          try {
            final name =
                '${(src as Map)['name'] ?? src['id'] ?? ''}';
            final res = await fetchDynamic(
              _dio,
              '$_base/api/stream?$query&source='
              '${Uri.encodeComponent('${src['id']}')}',
              headers: _headers,
            );
            if (res == null) return const <ScrapedSource>[];
            return parseWillowAnswer(res, fallback: name);
          } catch (_) {
            return const <ScrapedSource>[];
          }
        }));
        for (final list in results) {
          for (final s in list) {
            if (seen.add(s.url)) out.add(s);
          }
        }
      }
      return out;
    } catch (e) {
      log('scraper willow: $e');
      return const [];
    }
  }
}

/// Pure parser: `qualities` rows plus a bare `src`, named after
/// `source.name`/`source.id`.
List<ScrapedSource> parseWillowAnswer(dynamic data, {String? fallback}) {
  if (data is! Map) return const [];
  final rawSource = dig(data, ['source']);
  final name = rawSource is Map
      ? firstString(rawSource.cast<String, dynamic>(), ['name', 'id'])
      : '';
  final label = name.isEmpty ? (fallback ?? 'Default') : name;
  final out = <ScrapedSource>[];
  final qualities = data['qualities'];
  if (qualities is List) {
    for (final item in qualities) {
      if (item is! Map) continue;
      final url = dig(item, ['url']);
      if (url is! String || url.isEmpty) continue;
      var quality = truthy(item['quality'])
          ? '${item['quality']}'.trim()
          : 'Auto';
      if (quality == '0p') {
        quality = 'Auto';
      } else if (RegExp(r'^\d+$').hasMatch(quality)) {
        quality = '${quality}p';
      }
      out.add(ScrapedSource(
        provider: 'Willow · $label',
        title: quality,
        url: url,
        headers: WillowScraper._playbackHeaders,
      ));
    }
  }
  final src = data['src'];
  if (src is String && src.isNotEmpty) {
    out.add(ScrapedSource(
      provider: 'Willow · $label',
      title: 'Auto',
      url: src,
      headers: WillowScraper._playbackHeaders,
    ));
  }
  return out;
}
