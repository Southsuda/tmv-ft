/// LMScript — films only, title lookup then one row per quality.
///
/// ```text
/// GET https://lmscript.xyz/v1/movies?filters[q]={title}&expand=streams
///     → {"items":[{"tmdb_prefix"|"tmdb_id"|"title","streams":
///                   {"1080p":…, "720p":…, …}}]}
/// ```
///
/// The entry matches on TMDB id or exact title; qualities come out in
/// `1080p → 720p → 480p → 360p` order.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class LmscriptScraper implements StreamScraper {
  LmscriptScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://lmscript.xyz';

  static const _playbackHeaders = {
    'Referer': 'https://lookmovie2.to/',
    'User-Agent': kScraperUserAgent,
  };

  /// Quality order the menu shows, whatever the answer's key order is.
  static const qualityOrder = ['1080p', '720p', '480p', '360p'];

  @override
  String get id => 'lmscript';

  @override
  String get label => 'LMScript';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    // Films only: the endpoint has no episode path that passed checks.
    if (request.isTv) return const [];
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, false);
      if (meta.title.isEmpty) return const [];
      final data = await fetchDynamic(
        _dio,
        '$_base/v1/movies?filters[q]=${Uri.encodeComponent(meta.title)}'
        '&expand=streams',
      );
      return parseLmscriptAnswer(data,
          tmdbId: request.tmdbId, title: meta.title);
    } catch (e) {
      log('scraper lmscript: $e');
      return const [];
    }
  }
}

/// Pure parser: first entry matching TMDB id or title, streams in ladder order.
List<ScrapedSource> parseLmscriptAnswer(
  dynamic data, {
  required int tmdbId,
  required String title,
}) {
  final items = dig(data, ['items']);
  if (items is! List) return const [];
  Map<String, dynamic>? movie;
  final lower = title.toLowerCase();
  for (final item in items) {
    if (item is! Map) continue;
    if ('${item['tmdb_prefix']}' == '$tmdbId' ||
        '${item['tmdb_id']}' == '$tmdbId' ||
        (item['title'] is String &&
            (item['title'] as String).toLowerCase() == lower)) {
      movie = item.cast<String, dynamic>();
      break;
    }
  }
  if (movie == null) return const [];
  final streams = movie['streams'];
  if (streams is! Map) return const [];
  final keys = streams.keys.map((k) => '$k').toList()
    ..sort((a, b) {
      final ia = LmscriptScraper.qualityOrder.indexOf(a);
      final ib = LmscriptScraper.qualityOrder.indexOf(b);
      if (ia != -1 && ib != -1) return ia - ib;
      if (ia != -1) return -1;
      if (ib != -1) return 1;
      return 0;
    });
  return [
    for (final r in keys)
      ScrapedSource(
        provider: 'LMScript · $r',
        title: r,
        url: '${streams[r]}',
        headers: LmscriptScraper._playbackHeaders,
      ),
  ];
}
