/// MovieBox (`net79.cc`) — one JSON answer with sized rows.
///
/// ```text
/// GET https://net79.cc/api/embed-tmdb/{tmdb}?type=movie
/// GET https://net79.cc/api/embed-tmdb/{tmdb}?type=tv&se={s}&ep={e}
///     → {"ok":…, "noSource"?:…, "streams":[{"url","resolution","size"}],
///         "mp4"?:…, "resolution"?:…}
/// ```
///
/// Played with an `mzfi.me` referer.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class MovieboxScraper implements StreamScraper {
  MovieboxScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://net79.cc';

  static const _headers = {
    'Accept': 'application/json',
    'Referer': '$_base/',
    'Origin': _base,
    'User-Agent': kScraperUserAgent,
  };

  static const _playbackHeaders = {'Referer': 'https://mzfi.me/'};

  @override
  String get id => 'moviebox';

  @override
  String get label => 'MovieBox';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final url = request.isTv
          ? '$_base/api/embed-tmdb/${request.tmdbId}?type=tv'
              '&se=${request.season ?? 1}&ep=${request.episode ?? 1}'
          : '$_base/api/embed-tmdb/${request.tmdbId}?type=movie';
      final data = await fetchDynamic(_dio, url, headers: _headers);
      return parseMovieboxAnswer(data);
    } catch (e) {
      log('scraper moviebox: $e');
      return const [];
    }
  }
}

/// Pure parser: `streams`, else the `mp4` fallback with its resolution.
List<ScrapedSource> parseMovieboxAnswer(dynamic data) {
  if (!truthy(dig(data, ['ok'])) || truthy(dig(data, ['noSource']))) {
    return const [];
  }
  final dataMap = data is Map ? data : const {};
  final rawList = dataMap['streams'];
  final list = rawList is List && rawList.isNotEmpty
      ? rawList
      : (truthy(dataMap['mp4'])
          ? [
              {
                'url': dataMap['mp4'],
                'resolution': firstString(
                  dataMap.cast<String, dynamic>(),
                  ['resolution'],
                ),
              },
            ]
          : const []);
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final item in list) {
    if (item is! Map) continue;
    final url = dig(item, ['url']);
    if (url is! String || !url.startsWith('http') || !seen.add(url)) continue;
    final res =
        truthy(item['resolution']) ? '${item['resolution']}p' : '720p';
    final size = formatMovieboxSize(item['size']);
    out.add(ScrapedSource(
      provider: 'MovieBox $res${size.isEmpty ? '' : ' [$size]'}',
      title: res,
      url: url,
      headers: MovieboxScraper._playbackHeaders,
    ));
  }
  return out;
}

/// Bytes → `2.40 GB` / `850 MB`, empty when the answer carries no size.
String formatMovieboxSize(dynamic bytes) {
  final n = bytes is num ? bytes : num.tryParse('$bytes');
  if (n == null || n <= 0) return '';
  final gb = n / (1024 * 1024 * 1024);
  if (gb >= 1) return '${gb.toStringAsFixed(2)} GB';
  return '${(n / (1024 * 1024)).round()} MB';
}
