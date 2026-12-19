/// 111477 — a Stremio addon that answers with direct MP4/MKV links.
///
/// The addon encodes its upstream base URL in the manifest path:
///
///     https://st.111477.xyz/config/<base64url("https://a.111477.xyz/")>/
///         manifest.json
///         stream/movie/tmdb:603.json
///         stream/series/tmdb:1396:1:1.json
///
/// It accepts `tmdb:` ids, so no IMDb lookup is needed, and every entry is a
/// direct range-served file — exactly what the native player already plays.
/// These are the file-granularity sources PlayTorrio lists as
/// "PlayTorrioHTTP · 111477": one row per release, with its own quality and
/// size.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../shared/logger.dart';
import 'stream_scraper.dart';

class One11477Scraper implements StreamScraper {
  One11477Scraper({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 12),
              headers: {
                'User-Agent': _userAgent,
                'Accept': 'application/json',
              },
            ));

  static const String _userAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  static const String _host = 'https://st.111477.xyz';

  /// The upstream the addon resolves against, baked into its config path.
  /// The `::sort=file-desc::limit=3` suffix is part of the config the addon
  /// expects — without it the listing order and fan-out differ.
  static const String _upstream =
      'https://a.111477.xyz/::sort=file-desc::limit=3';

  static final String _config =
      base64Url.encode(utf8.encode(_upstream)).replaceAll('=', '');

  final Dio _dio;

  @override
  String get id => '111477';

  @override
  String get label => '111477';

  @override
  bool get needsImdb => true;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    // IMDb first, `tmdb:` as fallback — the addon answers both, but IMDb ids
    // hit the cached upstream entries while bare tmdb ids sometimes miss.
    final imdb = request.imdbId;
    if (imdb != null && imdb.isNotEmpty) {
      final found = await _fetch(imdb, request);
      if (found.isNotEmpty) return found;
    }
    final kind = request.isTv ? 'series' : 'movie';
    final id = request.isTv
        ? 'tmdb:${request.tmdbId}:${request.season ?? 1}:${request.episode ?? 1}'
        : 'tmdb:${request.tmdbId}';
    return _fetch(id, request, kind: kind);
  }

  Future<List<ScrapedSource>> _fetch(String id, ScrapeRequest request,
      {String? kind}) async {
    final k = kind ?? (request.isTv ? 'series' : 'movie');
    final url = '$_host/config/$_config/stream/$k/$id.json';
    final res = await _dio.get<dynamic>(url);
    final found = parseStreams(res.data);
    if (found.isEmpty) log('scraper 111477: empty for $k $id');
    return found;
  }

  /// Pure: fixture-testable without a socket.
  @visibleForTesting
  static List<ScrapedSource> parseStreams(dynamic data) {
    if (data is! Map) return const [];
    final raw = data['streams'];
    if (raw is! List) return const [];
    final out = <ScrapedSource>[];
    for (final entry in raw) {
      if (entry is! Map) continue;
      final title = entry['title']?.toString().trim() ?? '';
      final url = entry['url']?.toString().trim() ?? '';
      // Stremio addons may answer with `infoHash`/`externalUrl` instead of a
      // playable link; those need a torrent client or a browser, not libmpv.
      if (url.isEmpty || !url.startsWith('http')) continue;
      out.add(ScrapedSource(
        provider: '111477',
        title: title.isEmpty ? '111477 stream' : title,
        url: url,
      ));
    }
    return out;
  }
}
