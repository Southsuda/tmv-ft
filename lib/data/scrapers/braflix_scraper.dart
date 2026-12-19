/// Braflix — one JSON answer, one DASH row.
///
/// ```text
/// GET https://braflix.dev/api/play/movie/{tmdb}
/// GET https://braflix.dev/api/play/tv/{tmdb}/{s}/{e}
///     → {"status":"ready","result":{"file":{"stream":…},
///                                  "source":{"quality":"1080,720,480"}}}
/// ```
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class BraflixScraper implements StreamScraper {
  BraflixScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://braflix.dev';

  static const _headers = {
    'Origin': _base,
    'Referer': '$_base/',
    'User-Agent': kScraperUserAgent,
    'Accept': 'application/json, text/plain, */*',
  };

  static const _playbackHeaders = {'Origin': _base, 'Referer': '$_base/'};

  @override
  String get id => 'braflix';

  @override
  String get label => 'BraFlix';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final path = request.isTv
          ? '/api/play/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '/api/play/movie/${request.tmdbId}';
      final data = await fetchDynamic(_dio, '$_base$path', headers: _headers);
      final found = parseBraflixAnswer(data);
      if (found == null) return const [];
      return [found];
    } catch (e) {
      log('scraper braflix: $e');
      return const [];
    }
  }
}

/// Pure parser: `ready` + stream URL becomes the single row, labelled with the
/// best advertised quality.
ScrapedSource? parseBraflixAnswer(dynamic data) {
  final raw = dig(data, ['result', 'file', 'stream']);
  if (dig(data, ['status']) != 'ready' || raw is! String || raw.isEmpty) {
    return null;
  }
  final full = raw.startsWith('http') ? raw : '${BraflixScraper._base}$raw';
  final source = dig(data, ['result', 'source']);
  final advertised = source is Map
      ? firstString(source.cast<String, dynamic>(), ['quality'])
      : '';
  final parts = advertised
      .split(',')
      .map((x) => x.trim())
      .where((x) => x.isNotEmpty)
      .toList();
  var maxQ = 0;
  for (final p in parts) {
    final n = int.tryParse(RegExp(r'^\d+').stringMatch(p) ?? '') ?? 0;
    if (n > maxQ) maxQ = n;
  }
  final summary =
      parts.isNotEmpty ? parts.map((x) => '${x}p').join('/') : 'DASH';
  return ScrapedSource(
    provider: 'BraFlix · DASH ($summary)',
    title: maxQ > 0 ? '${maxQ}p' : 'Auto',
    url: full,
    headers: BraflixScraper._playbackHeaders,
  );
}
