/// PurStream (`purstream.ad`) — title search, then one stream call.
///
/// ```text
/// GET https://api.purstream.ad/api/v1/search-bar/search/{title}
///     → {"data":{"items":{"movies":{"items":[{type,title,release_date,id}]}}}}
/// GET https://api.purstream.ad/api/v1/stream/{id}[/episode?season=&episode=]
///     → {"type":"success","data":{"items":{"sources":[{stream_url,
///         source_name,format}]}}}
/// ```
///
/// Matched by exact lowercase title, then by year; falls back to the first
/// entry of the right type. The stream answer's first entry with a `stream_url`
/// wins — one row, not a menu.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class PurstreamScraper implements StreamScraper {
  PurstreamScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  // The site host 301s and the API does not live on it: `api.purstream.ad`
  // answers the JSON (verified live 2026-11-16).
  static const _domain = 'https://api.purstream.ad';
  static const _apiBase = '$_domain/api/v1';

  static const _searchHeaders = {
    'User-Agent': kScraperUserAgent,
    'Accept': 'application/json, text/plain, */*',
    'Referer': '$_domain/',
    'Origin': _domain,
    'X-Requested-With': 'XMLHttpRequest',
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_domain/',
  };

  @override
  String get id => 'purstream';

  @override
  String get label => 'PurStream';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final type = request.isTv ? 'tv' : 'movie';
      final search = await fetchDynamic(
        _dio,
        '$_apiBase/search-bar/search/${Uri.encodeComponent(meta.title)}',
        headers: _searchHeaders,
      );
      final items =
          dig(search, ['data', 'items', 'movies', 'items']);
      if (items is! List) return const [];
      final match =
          pickPurstreamMatch(items, type: type, title: meta.title, year: meta.year);
      if (match == null) return const [];
      final id = match['id'];
      if (id == null) return const [];
      final streamUrl = request.isTv
          ? '$_apiBase/stream/$id/episode'
              '?season=${request.season ?? 1}&episode=${request.episode ?? 1}'
          : '$_apiBase/stream/$id';
      final js = await fetchDynamic(_dio, streamUrl, headers: _searchHeaders);
      final found = parsePurstreamStream(js);
      if (found == null) return const [];
      return [
        ScrapedSource(
          provider: 'PurStream',
          title: found.quality,
          url: found.url,
          headers: _playbackHeaders,
        ),
      ];
    } catch (e) {
      log('scraper purstream: $e');
      return const [];
    }
  }
}

/// One stream out of a `{"type":"success",…}` answer.
class PurstreamStream {
  const PurstreamStream({required this.url, required this.quality});

  final String url;
  final String quality;
}

/// Exact title match (lowercased) + year prefix, else the first entry of the
/// right type. Pure so fixtures pin it.
Map<String, dynamic>? pickPurstreamMatch(
  List items, {
  required String type,
  required String title,
  required String year,
}) {
  final lower = title.toLowerCase();
  Map<String, dynamic>? firstOfType;
  for (final item in items) {
    if (item is! Map) continue;
    if (item['type'] != type) continue;
    firstOfType ??= item.cast<String, dynamic>();
    final itemTitle = '${item['title'] ?? ''}'.toLowerCase();
    if (itemTitle != lower) continue;
    if (year.isNotEmpty) {
      final date = '${item['release_date'] ?? ''}';
      if (!date.startsWith(year)) continue;
    }
    return item.cast<String, dynamic>();
  }
  return firstOfType;
}

/// First source with a `stream_url` out of a successful stream answer.
PurstreamStream? parsePurstreamStream(dynamic js) {
  if (dig(js, ['type']) != 'success') return null;
  final sources = dig(js, ['data', 'items', 'sources']);
  if (sources is! List) return null;
  for (final s in sources) {
    if (s is! Map) continue;
    final url = s['stream_url'];
    if (url is! String || url.isEmpty || !url.startsWith('http')) continue;
    return PurstreamStream(
      url: url,
      quality: '${s['source_name'] ?? 'Auto'}',
    );
  }
  return null;
}
