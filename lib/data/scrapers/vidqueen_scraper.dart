/// VidQueen — five server variants, each answer parsed the same way.
///
/// ```text
/// GET https://api.vidqueen.st/movie?id={tmdb}&mode=json&sources=s1&hevc=1
/// GET https://api.vidqueen.st/tv?id={tmdb}&season=&episode=&mode=json&…
///     → {"source":{"label"?,"manifest"?,"qualities"?,"url"?,"h"?}}
/// ```
///
/// `manifest` is an inline HLS master (one row per variant), `qualities` with
/// mp4 rows become file rows, else the bare `url` becomes the row.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VidqueenScraper implements StreamScraper {
  VidqueenScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://api.vidqueen.st';
  static const _origin = 'https://vidqueen.st';
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

  static const _headers = {
    'User-Agent': _ua,
    'Accept': 'application/json',
    'Origin': _origin,
    'Referer': '$_origin/',
  };

  static const _playbackHeaders = {
    'User-Agent': _ua,
    'Origin': _origin,
    'Referer': '$_origin/',
  };

  static const _servers = [
    ('Bloodstone', 'sources=s1&hevc=1'),
    ('Garnet', 'sources=s2&hevc=1&vh=1'),
    ('Ruby', 'sources=s3&hevc=1&vh=1'),
    ('Obsidian', 'sources=s4&sw=1'),
    ('Jet', 'sources=s5&hevc=1&vh=1'),
  ];

  @override
  String get id => 'vidqueen';

  @override
  String get label => 'VidQueen';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final prefix = request.isTv
          ? 'tv?id=${request.tmdbId}&season=${request.season ?? 1}'
              '&episode=${request.episode ?? 1}&mode=json'
          : 'movie?id=${request.tmdbId}&mode=json';
      final responses = await Future.wait([
        for (final s in _servers)
          getRaw(_dio, '$_base/$prefix&${s.$2}',
                  headers: _headers,
                  timeout: const Duration(seconds: 10))
              .then((res) => res == null || res.status >= 300
                  ? null
                  : _labeled(s.$1, res.body))
              .catchError((Object _) => null),
      ]);
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final r in responses) {
        if (r == null) continue;
        for (final s in parseVidqueenSource(r.$1, r.$2)) {
          if (seen.add(s.url)) out.add(s);
        }
      }
      return out;
    } catch (e) {
      log('scraper vidqueen: $e');
      return const [];
    }
  }

  (String, dynamic)? _labeled(String server, String body) {
    try {
      final data = jsonDecode(body);
      if (!truthy(dig(data, ['source']))) return null;
      return (server, dig(data, ['source']));
    } catch (_) {
      return null;
    }
  }
}

/// Pure parser for one server's `source` answer: manifest variants, mp4
/// qualities, then the bare url. [server] names the variant tried.
List<ScrapedSource> parseVidqueenSource(String server, dynamic src) {
  if (src is! Map) return const [];
  final label = '${firstString(src.cast<String, dynamic>(), ['label'])}';
  final name = label.isEmpty ? server : label;
  final out = <ScrapedSource>[];
  final seen = <String>{};
  void add(String url, String quality) {
    if (url.isEmpty || !seen.add(url)) return;
    out.add(ScrapedSource(
      provider: 'VidQueen · $name',
      title: quality,
      url: url,
      headers: VidqueenScraper._playbackHeaders,
    ));
  }

  final manifest = src['manifest'];
  if (manifest is String && manifest.isNotEmpty) {
    final lines = manifest.split('\n').map((l) => l.trim()).toList();
    for (var i = 0; i < lines.length; i++) {
      if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
      final u = i + 1 < lines.length ? lines[i + 1] : '';
      if (!u.startsWith('http')) continue;
      final m = RegExp(r'RESOLUTION=\d+x(\d+)', caseSensitive: false)
          .firstMatch(lines[i]);
      add(u, m == null ? '1080p' : '${m[1]}p');
    }
  }
  final qs = src['qualities'];
  final hasMp4 = qs is List && qs.any((x) => dig(x, ['type']) == 'mp4');
  if (hasMp4) {
    for (final x in qs) {
      final u = dig(x, ['url']);
      if (u is! String || u.isEmpty) continue;
      add(u, _normQuality(x is Map ? x['quality'] : null));
    }
  }
  final u = src['url'];
  final h = src['h'];
  if (truthy(u) && !hasMp4 && !(manifest is String && manifest.isNotEmpty)) {
    var raw = '1080p';
    if (truthy(h)) {
      raw = '${h}p';
    } else {
      final first = qs is List && qs.isNotEmpty ? qs.first : null;
      final q = first is Map ? dig(first, ['quality']) : null;
      if (q != null && '$q' != 'Auto') raw = '$q';
    }
    add('$u', _normQuality(raw));
  }
  return out;
}

/// Bare numbers gain their `p`; empty becomes the 1080p this source defaults.
String _normQuality(dynamic v) {
  if (!truthy(v)) return '1080p';
  final s = '$v'.trim();
  return RegExp(r'^\d+$').hasMatch(s) ? '${s}p' : s;
}
