/// 3EyedRaven — one slug URL, one stream.
///
/// ```text
/// GET https://3eyedraven.watch/api/stream/{slug}-{tmdb}
///     [?season=&episode= for TV]
///     → {"stream":{"url","format"}}
/// ```
///
/// The slug is the title the TMDB proxy returns, dashed.
/// Unknown slugs answer non-200 and cost one log line.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class ThreeEyedRavenScraper implements StreamScraper {
  ThreeEyedRavenScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://3eyedraven.watch';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Accept': 'application/json',
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'threeyedraven';

  @override
  String get label => '3EyedRaven';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final identifier = '${slugify(meta.title)}-${request.tmdbId}';
      final url = request.isTv
          ? '$_base/api/stream/$identifier'
              '?season=${request.season ?? 1}&episode=${request.episode ?? 1}'
          : '$_base/api/stream/$identifier';
      final data = await fetchDynamic(_dio, url, headers: _headers);
      final found = parseThreeEyedRavenAnswer(data);
      if (found == null) return const [];
      return [found];
    } catch (e) {
      log('scraper threeyedraven: $e');
      return const [];
    }
  }
}

/// Pure parser for the `{"stream":{…}}` answer. Relative URLs resolve against
/// the site; anything else is not a stream.
ScrapedSource? parseThreeEyedRavenAnswer(dynamic data) {
  final u = dig(data, ['stream', 'url']);
  if (u is! String || u.isEmpty) return null;
  final url = u.startsWith('http')
      ? u
      : '${ThreeEyedRavenScraper._base}${u.startsWith('/') ? '' : '/'}$u';
  if (!url.startsWith('http')) return null;
  final stream = dig(data, ['stream']);
  final isHls = stream is Map && stream['format'] == 'hls';
  return ScrapedSource(
    provider: '3EyedRaven',
    title: isHls ? 'HLS · 1080p' : '1080p',
    url: url,
    headers: ThreeEyedRavenScraper._headers,
  );
}
