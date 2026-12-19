/// FrameX + its StreamOS relay — JSON answers plus HEAD-probed relays.
///
/// ```text
/// GET https://api.framextv.cc/api/stream?type=movie&id={tmdb}&codecs=hevc
/// GET https://api.framextv.cc/api/stream?type=tv&id=&season=&episode=&codecs=hevc
///     (+ &provider=sparky / &provider=titan)
///     → {"success":…, "provider"?, "sources":[{"url","server","quality","type"}]}
/// HEAD https://api.streamos.top/api/relay/hls?id=&kind=&season?&episode?
///      [&server={miami,…}]
///     → 2xx means the relay URL itself is the stream (labelled 1080p HLS)
/// ```
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class FramexScraper implements StreamScraper {
  FramexScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _framexBase = 'https://api.framextv.cc';
  static const _streamOsBase = 'https://api.streamos.top';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

  static const _framexHeaders = {
    'User-Agent': _ua,
    'Referer': 'https://framextv.cc/',
    'Origin': 'https://framextv.cc',
    'Accept': 'application/json, text/plain, */*',
  };

  static const _streamOsHeaders = {
    'User-Agent': _ua,
    'Referer': 'https://streamos.top/',
    'Origin': 'https://streamos.top',
  };

  static const _playbackHeaders = {
    'User-Agent': _ua,
    'Referer': 'https://framextv.cc/',
    'Origin': 'https://framextv.cc',
  };

  static const _relayServers = [
    'auto',
    'miami',
    'boise',
    'vegas',
    'reno',
    'oakland',
    'seattle',
    'phoenix',
  ];

  @override
  String get id => 'framex';

  @override
  String get label => 'FrameX';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final fq = request.isTv
          ? 'type=tv&id=${request.tmdbId}&season=${request.season ?? 1}'
              '&episode=${request.episode ?? 1}&codecs=hevc'
          : 'type=movie&id=${request.tmdbId}&codecs=hevc';
      final sq = request.isTv
          ? 'id=${request.tmdbId}&season=${request.season ?? 1}'
              '&episode=${request.episode ?? 1}&kind=tv'
          : 'id=${request.tmdbId}&kind=movie';
      final framex = Future.wait([
        for (final u in [
          '$_framexBase/api/stream?$fq',
          '$_framexBase/api/stream?$fq&provider=sparky',
          '$_framexBase/api/stream?$fq&provider=titan',
        ])
          getRaw(_dio, u,
                  headers: _framexHeaders,
                  timeout: const Duration(seconds: 10))
              .then((res) => res == null || res.status >= 300
                  ? null
                  : parseFramexAnswer(res.body))
              .catchError((Object _) => null),
      ]);
      final relays = Future.wait([
        for (final server in _relayServers)
          () async {
            final url = '$_streamOsBase/api/relay/hls?$sq'
                '${server == 'auto' ? '' : '&server=$server'}';
            final status = await headStatus(_dio, url,
                headers: _streamOsHeaders,
                timeout: const Duration(seconds: 10));
            if (status == null || status >= 300) return null;
            return ScrapedSource(
              provider: 'StreamOS · ${server.toUpperCase()}',
              title: '1080p',
              url: url,
              headers: _streamOsHeaders,
            );
          }(),
      ]);
      final results = await framex;
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final list in results) {
        if (list == null) continue;
        for (final s in list) {
          if (seen.add(s.url)) out.add(s);
        }
      }
      for (final s in await relays) {
        if (s != null && seen.add(s.url)) out.add(s);
      }
      return out;
    } catch (e) {
      log('scraper framex: $e');
      return const [];
    }
  }
}

/// Pure parser for one FrameX `{"success",sources:[…]}` answer. Null when the
/// answer is not a success envelope (including unparsable bodies).
List<ScrapedSource>? parseFramexAnswer(String body) {
  dynamic data;
  try {
    data = jsonDecode(body);
  } catch (_) {
    return null;
  }
  if (!truthy(dig(data, ['success']))) return null;
  final sources = dig(data, ['sources']);
  if (sources is! List) return null;
  final fallbackProvider =
      data is Map ? firstString(data.cast<String, dynamic>(), ['provider']) : '';
  final out = <ScrapedSource>[];
  for (final src in sources) {
    if (src is! Map) continue;
    final url = dig(src, ['url']);
    if (url is! String || url.isEmpty) continue;
    final map = src.cast<String, dynamic>();
    final server = firstString(map, ['server']);
    final quality = firstString(map, ['quality']);
    out.add(ScrapedSource(
      provider: 'FrameX · '
          '${server.isEmpty ? (fallbackProvider.isEmpty ? 'Direct' : fallbackProvider) : server}',
      title: quality.isEmpty ? 'Auto' : quality,
      url: url,
      headers: FramexScraper._playbackHeaders,
    ));
  }
  return out;
}
