/// ThugTV — one JSON answer, with a resolve step for indirect rows.
///
/// ```text
/// GET https://api.thugtv.online/api/stream/movie/{tmdb}
/// GET https://api.thugtv.online/api/stream/tv/{tmdb}/{s}/{e}
///     → {"sources":[{"type","url"?,"name"?,"label"?,"quality"?,
///                     "resolvePath"?}]}
/// GET https://thugtv.online/api{resolvePath} → {"source":{"url",…}}
/// ```
///
/// `type == "embed"` rows are players, not files, and are skipped.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class ThugtvScraper implements StreamScraper {
  ThugtvScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://thugtv.online';
  static const _apiBase = 'https://api.thugtv.online/api';

  static const _headers = {
    'Accept': 'application/json',
    'Referer': '$_base/',
    'Origin': _base,
    'User-Agent': kScraperUserAgent,
  };

  static const _playbackHeaders = {
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'thugtv';

  @override
  String get label => 'ThugTV';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final path = request.isTv
          ? '/stream/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '/stream/movie/${request.tmdbId}';
      final data = await fetchDynamic(_dio, '$_apiBase$path', headers: _headers);
      final sources = dig(data, ['sources']);
      if (sources is! List) return const [];
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final src in sources) {
        if (src is! Map || src['type'] == 'embed') continue;
        final direct = src['url'];
        if (direct is String && direct.startsWith('http')) {
          if (!seen.add(direct)) continue;
          out.add(_row(
            url: direct,
            name: firstString(src, ['name', 'label']),
            quality: firstString(src, ['quality']),
          ));
          continue;
        }
        final rp = src['resolvePath'];
        if (rp is! String || rp.isEmpty) continue;
        final clean = rp.startsWith('/') ? rp : '/$rp';
        try {
          final resolved =
              await fetchDynamic(_dio, '$_base/api$clean', headers: _headers);
          final url = dig(resolved, ['source', 'url']);
          if (url is! String || !url.startsWith('http') || !seen.add(url)) {
            continue;
          }
          final s = dig(resolved, ['source']);
          out.add(_row(
            url: url,
            name: firstString(
              s is Map ? s : const {},
              ['name', 'label'],
            ).ifEmpty(firstString(src, ['name'])),
            quality: firstString(
              s is Map ? s : const {},
              ['quality'],
            ).ifEmpty(firstString(src, ['quality'])),
          ));
        } catch (e) {
          log('scraper thugtv: resolve failed: $e');
        }
      }
      return out;
    } catch (e) {
      log('scraper thugtv: $e');
      return const [];
    }
  }

  ScrapedSource _row({
    required String url,
    required String name,
    required String quality,
  }) {
    final q = quality.isEmpty ? 'Auto' : quality;
    return ScrapedSource(
      provider: 'ThugTV · ${name.isEmpty ? 'Direct' : name} ($q)',
      title: q,
      url: url,
      headers: _playbackHeaders,
    );
  }
}

extension on String {
  String ifEmpty(String other) => isEmpty ? other : this;
}
