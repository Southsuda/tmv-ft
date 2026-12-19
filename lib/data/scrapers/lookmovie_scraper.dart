/// LookMovie — search, storage hash, then a security-gated JSON answer.
///
/// ```text
/// GET {domain}/api/v1/{movies|shows}/do-search/?q={title}
///     → {"result":[{"slug","year","title","id_movie"|"id"}]}
/// GET {domain}/{movies|shows}/play/{slug}
///     → page carrying  window["movie_storage"] = {hash, expires}
/// GET {domain}/api/v1/security/{movie|episode}-access
///     ?id_{movie|episode}={id}&hash={hash}&expires={expires}
///     → {"streams":{"1080p":"…m3u8",…}} (or result/data wrappers of it)
/// ```
///
/// TV resolves the episode's numeric id from the seasons JSON first (fast
/// path), else from `id_episode` markers near the S/E context, else from
/// `data-season/data-episode/data-id` attributes. Domains rotate; each is
/// tried in order until the search answers.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class LookmovieScraper implements StreamScraper {
  LookmovieScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _domains = [
    'https://www.lookmovie2.to',
    'https://lookmovie2.to',
    'https://lookmovie.foundation',
  ];

  @override
  String get id => 'lookmovie';

  @override
  String get label => 'LookMovie';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final type = request.isTv ? 'shows' : 'movies';
      Map<String, dynamic>? match;
      String? base;
      for (final b in _domains) {
        final data = await fetchDynamic(
          _dio,
          '$b/api/v1/$type/do-search/?q=${Uri.encodeComponent(meta.title)}',
          headers: _searchHeaders(b),
        );
        final results = dig(data, ['result']);
        if (results is! List || results.isEmpty) continue;
        final found = pickLookmovieMatch(
          results,
          title: meta.title,
          year: meta.year,
        );
        if (found != null) {
          match = found;
          base = b;
          break;
        }
      }
      final slug = match?['slug'];
      if (match == null || base == null || slug is! String || slug.isEmpty) {
        return const [];
      }
      final page = await getRaw(_dio, '$base/$type/play/$slug',
          headers: _pageHeaders(base));
      if (page == null || page.status >= 300 || page.body.isEmpty) {
        return const [];
      }
      final storage = extractLookmovieStorage(page.body);
      if (storage == null) return const [];
      String? streamId;
      if (request.isTv) {
        streamId = extractLookmovieEpisodeId(
          page.body,
          season: request.season ?? 1,
          episode: request.episode ?? 1,
        );
      } else {
        streamId = '${match['id_movie'] ?? match['id'] ?? ''}';
      }
      if (streamId == null || streamId.isEmpty) return const [];
      final kind = request.isTv ? 'episode' : 'movie';
      final data = await fetchDynamic(
        _dio,
        '$base/api/v1/security/$kind-access'
        '?id_$kind=$streamId&hash=${storage.hash}&expires=${storage.expires}',
        headers: _searchHeaders(base),
      );
      final streams = dig(data, ['streams']) ??
          dig(data, ['result', 'streams']) ??
          dig(data, ['data', 'streams']) ??
          data;
      return parseLookmovieStreams(streams, origin: base);
    } catch (e) {
      log('scraper lookmovie: $e');
      return const [];
    }
  }
}

Map<String, String> _searchHeaders(String base) => {
      'User-Agent': kScraperUserAgent,
      'Accept': 'application/json',
      'Referer': '$base/',
      'X-Requested-With': 'XMLHttpRequest',
    };

Map<String, String> _pageHeaders(String base) => {
      'User-Agent': kScraperUserAgent,
      'Accept': 'text/html',
      'Referer': '$base/',
    };

/// Year match first, then exact title, then the first result.
Map<String, dynamic>? pickLookmovieMatch(
  List results, {
  required String title,
  required String year,
}) {
  Map<String, dynamic>? asMap(dynamic r) =>
      r is Map ? r.cast<String, dynamic>() : null;
  for (final r in results) {
    final m = asMap(r);
    if (m != null && '${m['year']}' == year && year.isNotEmpty) return m;
  }
  final lower = title.toLowerCase();
  for (final r in results) {
    final m = asMap(r);
    if (m != null &&
        '${m['title'] ?? ''}'.toLowerCase() == lower) {
      return m;
    }
  }
  return asMap(results.first);
}

/// The `{hash, expires}` pair inside the `movie_storage`/`show_storage` blob.
class LookmovieStorage {
  const LookmovieStorage({required this.hash, required this.expires});

  final String hash;
  final String expires;
}

LookmovieStorage? extractLookmovieStorage(String html) {
  final m = RegExp(
    'window\\[["\'](?:movie|show)_storage["\']\\]\\s*=\\s*\\{([^}]+)\\}',
    dotAll: true,
  ).firstMatch(html);
  if (m == null) return null;
  final body = m[1]!;
  final hash =
      RegExp("hash\\s*:\\s*['\"]([^'\"]+)['\"]").firstMatch(body)?[1];
  final expires = RegExp(r'expires\s*:\s*(\d+)').firstMatch(body)?[1];
  if (hash == null || expires == null) return null;
  return LookmovieStorage(hash: hash, expires: expires);
}

/// Episode numeric id: seasons JSON fast path, `id_episode` context scan,
/// then data-attribute fallback.
String? extractLookmovieEpisodeId(
  String html, {
  required int season,
  required int episode,
}) {
  final storage = RegExp(
    'window\\[["\'](?:movie|show)_storage["\']\\]\\s*=\\s*\\{([^}]+)\\}',
    dotAll: true,
  ).firstMatch(html);
  if (storage != null) {
    final seasons = RegExp(r'seasons\s*:\s*(\[[\s\S]+?\])\s*[,}]')
        .firstMatch(storage[1]!)?[1];
    if (seasons != null) {
      try {
        final list = jsonDecode(seasons) as List;
        final s = list.cast<dynamic>().firstWhere(
              (x) =>
                  x is Map &&
                  '${dig(x, ['season']) ?? dig(x, ['meta', 'season'])}' ==
                      '$season',
              orElse: () => null,
            );
        if (s is Map) {
          final eps = s['episodes'];
          dynamic ep;
          if (eps is List) {
            ep = eps.cast<dynamic>().firstWhere(
                  (x) => x is Map && '${dig(x, ['episode'])}' == '$episode',
                  orElse: () => null,
                );
          } else if (eps is Map) {
            ep = eps['$episode'];
          }
          if (ep is Map &&
              (ep['id_episode'] != null || ep['id'] != null)) {
            return '${ep['id_episode'] ?? ep['id']}';
          }
        }
      } catch (_) {}
    }
  }
  final splitRe =
      RegExp("id_episode['\"]?\\s*[:=]\\s*['\"]?(\\d+)['\"]?", caseSensitive: false);
  final ms = splitRe.allMatches(html).toList();
  for (var i = 0; i < ms.length; i++) {
    final before =
        html.substring(i == 0 ? 0 : ms[i - 1].end, ms[i].start);
    final after = html.substring(
        ms[i].end, i + 1 < ms.length ? ms[i + 1].start : html.length);
    final context = (before.length > 300
            ? before.substring(before.length - 300)
            : before) +
        (after.length > 300 ? after.substring(0, 300) : after);
    if (RegExp("['\"]?episode['\"]?\\s*[:=]\\s*['\"]?$episode['\"]?",
                caseSensitive: false)
            .hasMatch(context) &&
        RegExp("['\"]?season['\"]?\\s*[:=]\\s*['\"]?$season['\"]?",
                caseSensitive: false)
            .hasMatch(context)) {
      return ms[i][1];
    }
  }
  return RegExp(
            'data-season=["\']$season["\'][^>]*?data-episode=["\']$episode["\'][^>]*?data-id=["\'](\\d+)["\']',
            caseSensitive: false)
        .firstMatch(html)?[1] ??
      RegExp(
              'data-episode=["\']$episode["\'][^>]*?data-season=["\']$season["\'][^>]*?data-id=["\'](\\d+)["\']',
              caseSensitive: false)
          .firstMatch(html)?[1];
}

/// Every `.m3u8` entry becomes a row, keyed by its advertised quality.
List<ScrapedSource> parseLookmovieStreams(dynamic streams,
    {required String origin}) {
  if (streams is! Map) return const [];
  final headers = {
    'User-Agent': kScraperUserAgent,
    'Accept': 'application/json',
    'Referer': '$origin/',
    'X-Requested-With': 'XMLHttpRequest',
  };
  return [
    for (final e in streams.entries)
      if (e.value is String && (e.value as String).contains('.m3u8'))
        ScrapedSource(
          provider: 'LookMovie · ${e.key}',
          title: '${e.key}',
          url: e.value as String,
          headers: headers,
        ),
  ];
}
