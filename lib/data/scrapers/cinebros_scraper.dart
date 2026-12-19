/// CineBros — concatenated-JSON stream answer over one call.
///
/// ```text
/// GET https://cinebros.net/api/streams?tmdbId=&type=&title=[&seasonId]
///     [&episodeId][&year=]&runtime=
///     → `{…}{…}{…}` (brace-depth separated objects with `url`)
/// ```
///
/// Objects with `/stream/` in the URL sort first (direct relays), `blob=`
/// ones last. The referer is the watch page for the title.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class CinebrosScraper implements StreamScraper {
  CinebrosScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://cinebros.net';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Accept': '*/*',
    'Origin': _base,
    'Referer': '$_base/',
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'cinebros';

  @override
  String get label => 'CineBros';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      final referer = request.isTv
          ? '$_base/watch/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '$_base/watch/movie/${request.tmdbId}';
      final params = {
        'tmdbId': '${request.tmdbId}',
        'type': request.isTv ? 'tv' : 'movie',
        'title': meta.title.isNotEmpty ? meta.title : '${request.tmdbId}',
        if (request.isTv) ...{
          'seasonId': '${request.season ?? 1}',
          'episodeId': '${request.episode ?? 1}',
        },
        if (meta.year.isNotEmpty) 'year': meta.year,
        'runtime': meta.runtime,
      };
      final res = await getRaw(
        _dio,
        '$_base/api/streams?${Uri(queryParameters: params).query}',
        headers: {..._headers, 'Referer': referer},
        timeout: const Duration(seconds: 10),
      );
      if (res == null || res.status >= 300 || res.body.isEmpty) {
        return const [];
      }
      final out = parseCinebrosAnswer(res.body);
      out.sort((a, b) => _score(b) - _score(a));
      return out;
    } catch (e) {
      log('scraper cinebros: $e');
      return const [];
    }
  }
}

/// Split concatenated `{…}{…}` objects on brace depth, skipping strings.
List<dynamic> splitJsonObjects(String text, {dynamic Function(String)? decode}) {
  final items = <dynamic>[];
  var depth = 0, start = -1;
  var inString = false, escape = false;
  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (escape) {
      escape = false;
      continue;
    }
    if (c == r'\') {
      escape = true;
      continue;
    }
    if (c == '"') {
      inString = !inString;
      continue;
    }
    if (inString) continue;
    if (c == '{') {
      if (depth == 0) start = i;
      depth++;
    } else if (c == '}') {
      depth--;
      if (depth == 0 && start != -1) {
        try {
          items.add((decode ?? _defaultDecode)(text.substring(start, i + 1)));
        } catch (_) {}
        start = -1;
      }
    }
  }
  return items;
}

dynamic _defaultDecode(String s) => jsonDecode(s);

/// Pure parser: every object with an absolute URL becomes a row, `/stream/`
/// relays first, `blob=` trailers last.
List<ScrapedSource> parseCinebrosAnswer(String body) {
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final item in splitJsonObjects(body)) {
    if (item is! Map) continue;
    final url = dig(item, ['url']);
    if (url is! String || !url.startsWith('http') || !seen.add(url)) continue;
    var quality = 'Auto';
    if (truthy(item['quality'])) {
      final q = '${item['quality']}'.trim();
      quality = RegExp(r'^\d+$').hasMatch(q) ? '${q}p' : q;
    }
    final label =
        truthy(item['name']) ? 'CineBros · ${item['name']}' : 'CineBros ($quality)';
    out.add(ScrapedSource(
      provider: label,
      title: quality,
      url: url,
      headers: CinebrosScraper._playbackHeaders,
    ));
  }
  return out;
}

/// Relay-first ordering: `/stream/` URLs win, `blob=` trailers lose.
int _score(ScrapedSource s) {
  var n = 0;
  final m = RegExp(r'\d+').firstMatch(s.title);
  if (m != null) n += int.parse(m[0]!);
  if (s.url.contains('/stream/')) n += 10000;
  if (s.url.contains('blob=')) n -= 5000;
  return n;
}
