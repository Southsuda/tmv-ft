/// VidBolt (`vidbolt.xyz`) — one resolve call, then every source it names.
///
/// ```text
/// GET https://vidbolt.xyz/api/resolve?type=movie&id={tmdb}
/// GET https://vidbolt.xyz/api/resolve?type=tv&id={tmdb}&season=&episode=
///     → {"stream":{"server":…,"sources":[{"url","quality","kind","language"}],
///                   "url"?,"quality"?,"kind"?,"language"?}}
/// ```
///
/// The answer already carries direct file/HLS URLs; the only work is normalising
/// bare numeric qualities (`1080` → `1080p`) and guessing the transport from the
/// suffix when the answer does not say.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VidboltScraper implements StreamScraper {
  VidboltScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidbolt.xyz';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
    'Accept': 'application/json, text/plain, */*',
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
  };

  /// Playback headers for every row. File-level so the pure parser below can
  /// attach them without going through the class.
  static const playbackHeaders = _playbackHeaders;

  @override
  String get id => 'vidbolt';

  @override
  String get label => 'VidBolt';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final target = request.isTv
          ? '$_base/api/resolve?type=tv&id=${request.tmdbId}'
              '&season=${request.season ?? 1}&episode=${request.episode ?? 1}'
          : '$_base/api/resolve?type=movie&id=${request.tmdbId}';
      // The resolve can take a while; it still has to fit the registry budget.
      final res = await getRaw(_dio, target,
          headers: _headers, timeout: const Duration(seconds: 10));
      if (res == null || res.status >= 300 || res.body.isEmpty) {
        return const [];
      }
      return parseVidboltAnswer(res.body);
    } catch (e) {
      log('scraper vidbolt: $e');
      return const [];
    }
  }
}

/// Pure parser for the resolve body. Server name capitalises the first letter
/// (`direct` → `Direct`); one row per source plus one for a bare stream URL.
List<ScrapedSource> parseVidboltAnswer(String body) {
  dynamic data;
  try {
    data = jsonDecode(body);
  } catch (_) {
    return const [];
  }
  final stream = dig(data, ['stream']);
  if (stream is! Map) return const [];
  final out = <ScrapedSource>[];
  final seen = <String>{};

  final server = stream['server'];
  final name = server is String && server.isNotEmpty
      ? server[0].toUpperCase() + server.substring(1)
      : 'Direct';

  void add(String url, String quality, dynamic language) {
    if (url.isEmpty || !seen.add(url)) return;
    var q = quality.trim().isEmpty ? 'Auto' : quality.trim();
    if (RegExp(r'^\d+$').hasMatch(q)) q = '${q}p';
    out.add(ScrapedSource(
      provider: 'VidBolt · $name',
      title: [
        q,
        if (audioLabel(language) != null) audioLabel(language),
      ].join(' · '),
      url: url,
      headers: VidboltScraper.playbackHeaders,
    ));
  }

  final sources = stream['sources'];
  if (sources is List) {
    for (final item in sources) {
      if (item is! Map) continue;
      final url = dig(item, ['url']);
      if (url is! String) continue;
      add(url, '${item['quality'] ?? ''}', item['language']);
    }
  }
  final single = stream['url'];
  if (single is String) {
    add(single, '${stream['quality'] ?? 'Auto'}', stream['language']);
  }
  return out;
}
