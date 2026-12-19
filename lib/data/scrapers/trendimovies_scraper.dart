/// TrendiMovies — download links scraped out of Astro island props.
///
/// ```text
/// GET https://trendimovies.com/movie/{tmdb}
/// GET https://trendimovies.com/tv/{tmdb}  (or /show/{tmdb})
///     → page with <astro-island props="{…links…}"> JSON blobs
/// ```
///
/// Movie pages carry the links directly; TV pages carry `episodesBySeason`
/// plus `downloadsByEpisode`, joined on the episode id. Sizes ride in the row
/// name (`[1.2 GB]`), languages in parens.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class TrendimoviesScraper implements StreamScraper {
  TrendimoviesScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://trendimovies.com';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
    'Referer': '$_base/',
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
  };

  @override
  String get id => 'trendimovies';

  @override
  String get label => 'TrendiMovies';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      List<ScrapedSource> all = const [];
      if (!request.isTv) {
        final page = await getRaw(_dio, '$_base/movie/${request.tmdbId}',
            headers: _headers, timeout: const Duration(seconds: 10));
        if (page == null || page.status >= 300) return const [];
        for (final island in extractTrendimoviesIslands(page.body)) {
          final raw = dig(island, ['links']) ??
              dig(island, ['movie', 'downloads']) ??
              dig(island, ['downloads']) ??
              dig(island, ['movie', 'links']);
          final rows = parseTrendimoviesLinks(raw);
          if (rows.isNotEmpty) {
            all = rows;
            break;
          }
        }
      } else {
        String? html;
        for (final path in [
          '$_base/tv/${request.tmdbId}',
          '$_base/show/${request.tmdbId}',
        ]) {
          final page = await getRaw(_dio, path,
              headers: _headers, timeout: const Duration(seconds: 10));
          if (page != null && page.status < 300 && page.body.isNotEmpty) {
            html = page.body;
            break;
          }
        }
        if (html == null) return const [];
        dynamic bySeason, byEpisode;
        for (final island in extractTrendimoviesIslands(html)) {
          bySeason = dig(island, ['episodesBySeason']) ??
              dig(island, ['show', 'episodes']) ??
              dig(island, ['episodes']) ??
              bySeason;
          byEpisode = dig(island, ['downloadsByEpisode']) ??
              dig(island, ['downloads']) ??
              byEpisode;
          if (bySeason != null && byEpisode != null) break;
        }
        final eps = dig(bySeason, ['${request.season ?? 1}']);
        if (eps is List && byEpisode != null) {
          for (final ep in eps) {
            if (ep is Map &&
                '${dig(ep, ['episode_number'])}' ==
                    '${request.episode ?? 1}' &&
                ep['id'] != null) {
              all = parseTrendimoviesLinks(dig(byEpisode, ['${ep['id']}']));
              break;
            }
          }
        }
      }
      final ranked = List<ScrapedSource>.of(all)
        ..sort((a, b) =>
            _qualityRank(b.title) - _qualityRank(a.title));
      return ranked.take(8).toList();
    } catch (e) {
      log('scraper trendimovies: $e');
      return const [];
    }
  }
}

/// Astro island `props` attributes, HTML-unescaped and `[0/1, x]`-unwrapped.
List<dynamic> extractTrendimoviesIslands(String html) {
  final out = <dynamic>[];
  for (final m in RegExp('<astro-island[^>]*props="([^"]+)"')
      .allMatches(html)) {
    try {
      final decoded = m[1]!
          .replaceAll('&quot;', '"')
          .replaceAll('&amp;', '&')
          .replaceAll('&#39;', "'")
          .replaceAll('&lt;', '<')
          .replaceAll('&gt;', '>');
      final u = _unwrap(jsonDecode(decoded));
      if (u != null) out.add(u);
    } catch (_) {}
  }
  return out;
}

/// Recursively unwrap `[0|1, value]` tuples in island props.
dynamic _unwrap(dynamic v) {
  if (v is List) {
    if (v.length == 2 && (v[0] == 0 || v[0] == 1)) return _unwrap(v[1]);
    return v.map(_unwrap).toList();
  }
  if (v is Map) return {for (final e in v.entries) e.key: _unwrap(e.value)};
  return v;
}

/// One row per entry with an absolute URL. Type is sniffed from the entry's
/// own format fields, else the suffix (defaulting to MKV, a download site).
List<ScrapedSource> parseTrendimoviesLinks(dynamic raw) {
  if (raw is! List) return const [];
  final seen = <String>{};
  final out = <ScrapedSource>[];
  for (final item in raw) {
    if (item is! Map) continue;
    final url = dig(item, ['url']) ?? dig(item, ['file_url']) ?? dig(item, ['link']);
    if (url is! String || !url.startsWith('http') || !seen.add(url)) continue;
    var quality = '${item['quality'] ?? item['resolution'] ?? 'Auto'}';
    if (RegExp(r'^\d+$').hasMatch(quality.trim())) {
      quality = '${quality.trim()}p';
    }
    final size = item['file_size'] ?? item['size'];
    final lang = item['language'];
    var name = 'TrendiMovies · $quality';
    if (truthy(lang)) name += ' ($lang)';
    if (truthy(size)) name += ' [$size]';
    out.add(ScrapedSource(
      provider: name,
      title: quality,
      url: url,
      headers: TrendimoviesScraper._playbackHeaders,
    ));
  }
  return out;
}

/// 4K/2160 first, then numeric height.
int _qualityRank(String quality) {
  final s = quality.toLowerCase();
  if (s.contains('4k') || s.contains('2160')) return 2160;
  final m = RegExp(r'\d+').firstMatch(s);
  return m == null ? 0 : int.parse(m[0]!);
}
