/// FSOnline — WordPress search, ajax player, FileSuN embeds.
///
/// ```text
/// GET https://www3.fsonline.app/?s={title year}
///     → /film/{slug}/ or /seriale/{slug}/ link
/// GET …/episoade/{slug}-sezonul-{s}-episodul-{e}/  (TV)
///     → page with  movie-id="…"
/// POST …/wp-admin/admin-ajax.php  action=lazy_player&movieID=…
///     → data-vs="…" embed URLs with <span> labels
/// GET {FileSuN embed}  (label contains "filesun")
///     → file: "…m3u8" (else a generic file: "…" URL)
/// ```
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class FsonlineScraper implements StreamScraper {
  FsonlineScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _origin = 'https://www3.fsonline.app';
  static const _ajax = '$_origin/wp-admin/admin-ajax.php';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Origin': _origin,
    'Referer': '$_origin/',
  };

  @override
  String get id => 'fsonline';

  @override
  String get label => 'FSOnline';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final query = meta.year.isNotEmpty
          ? '${meta.title} ${meta.year}'
          : meta.title;
      final searchHtml = await fetchText(
        _dio,
        '$_origin/?s=${Uri.encodeComponent(query)}',
        headers: _headers,
      );
      if (searchHtml == null || searchHtml.isEmpty) return const [];
      final link = extractFsonlineLink(searchHtml, tv: request.isTv);
      if (link == null) return const [];
      final target = request.isTv
          ? '$_origin/episoade/${link.slug.replaceAll(RegExp(r'-\d{4}$'), '')}'
              '-sezonul-${request.season ?? 1}-episodul-${request.episode ?? 1}/'
          : link.url;
      final pageHtml =
          await fetchText(_dio, target, headers: _headers);
      if (pageHtml == null || pageHtml.isEmpty) return const [];
      final movieId = extractFsonlineMovieId(pageHtml);
      if (movieId == null) return const [];
      final ajaxHtml = await postText(
        _dio,
        _ajax,
        body: 'action=lazy_player&movieID=$movieId',
        headers: {
          ..._headers,
          'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
          'X-Requested-With': 'XMLHttpRequest',
          'Referer': target,
        },
      );
      if (ajaxHtml == null || ajaxHtml.status >= 300) return const [];
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final embed in extractFsonlineEmbeds(ajaxHtml.body)) {
        if (!embed.label.contains('filesun')) continue;
        try {
          final rHtml = await fetchText(_dio, embed.url, headers: {
            'Referer': _origin,
            'User-Agent': kScraperUserAgent,
          });
          if (rHtml == null || rHtml.isEmpty) continue;
          final file = extractFsonlineFile(rHtml);
          if (file == null || !seen.add(file)) continue;
          out.add(ScrapedSource(
            provider: 'FSOnline · FileSuN',
            title: file.contains('.m3u8') ? 'HLS' : 'MP4',
            url: file,
            headers: {
              'Referer': embed.url,
              'Origin': 'https://player.fsonline.app',
              'User-Agent': kScraperUserAgent,
            },
          ));
        } catch (_) {}
      }
      return out;
    } catch (e) {
      log('scraper fsonline: $e');
      return const [];
    }
  }
}

/// A search hit: watch URL plus the slug TV episode URLs derive from.
class FsonlineLink {
  const FsonlineLink({required this.url, required this.slug});

  final String url;
  final String slug;
}

/// First `/film/{slug}/` (or `/seriale/{slug}/`) hit on the search page.
FsonlineLink? extractFsonlineLink(String html, {required bool tv}) {
  final folder = tv ? 'seriale' : 'film';
  final m = RegExp(
    'href=["\'](https?://www3\\.fsonline\\.app/$folder/([^"\'/]+)/)["\']',
    caseSensitive: false,
  ).firstMatch(html);
  if (m == null) return null;
  return FsonlineLink(url: m[1]!, slug: m[2]!);
}

/// The `movie-id` the ajax player wants.
String? extractFsonlineMovieId(String html) =>
    RegExp("movie-id=[\"']([^\"']+)[\"']")
            .firstMatch(html)?[1] ??
        RegExp(r'movie-id=([^ >]+)').firstMatch(html)?[1];

/// One lazy-player embed: its URL plus the label next to it.
class FsonlineEmbed {
  const FsonlineEmbed({required this.url, required this.label});

  final String url;
  final String label;
}

/// Every `data-vs="…"` URL with its `<span>` label.
List<FsonlineEmbed> extractFsonlineEmbeds(String html) {
  final out = <FsonlineEmbed>[];
  var idx = 0;
  while (true) {
    idx = html.indexOf('data-vs="', idx);
    if (idx < 0) break;
    final start = idx + 9;
    final end = html.indexOf('"', start);
    if (end < 0) break;
    final url = html.substring(start, end);
    final spanStart = html.indexOf('<span>', end);
    final spanEnd = spanStart < 0 ? -1 : html.indexOf('</span>', spanStart);
    if (spanStart < 0 || spanEnd < 0) break;
    out.add(FsonlineEmbed(
      url: url,
      label: html.substring(spanStart + 6, spanEnd).trim().toLowerCase(),
    ));
    idx = spanEnd;
  }
  return out;
}

/// `file: "…m3u8"`, else any `file: "…"` URL. Backslash-escapes unescaped.
String? extractFsonlineFile(String html) {
  final m = RegExp("file:\\s*[\"'](https?://[^\"']+\\.m3u8[^\"']*)[\"']")
          .firstMatch(html) ??
      RegExp("[\"']?file[\"']?:\\s*[\"'](https?://[^\"']+)[\"']")
          .firstMatch(html);
  if (m == null) return null;
  return m[1]!.replaceAll(r'\/', '/');
}
