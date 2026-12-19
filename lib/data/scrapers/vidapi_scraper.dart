/// VidAPI (`vidapi.to`) — a public embed service, extracted natively.
///
/// The embed page is a player shell; the real data comes from a plain JSON API
/// that keys on **IMDB** (not TMDB), so the caller resolves the imdb id once:
///
/// ```
/// GET https://streamdata.vaplayer.ru/api.php?imdb=tt22084616&type=movie
///     headers: Referer https://nextgencloudfabric.com/embed/movie/<imdb>
///              Origin  https://nextgencloudfabric.com
///  → {"status_code":"200","data":{"title":…,"file_name":…,
///                                 "stream_urls":["https://…/pl/…", …]}}
/// ```
///
/// TV adds `&season=<s>&episode=<e>` and the referer becomes
/// `/embed/tv/<imdb>/<s>/<e>`.
///
/// Verified live 2026-10-25 on `tt22084616`: three stream URLs, each a real
/// master playlist (`200 application/vnd.apple.mpegurl`, 1.8 kB, `#EXT-X-STREAM-INF`
/// variants at 640x266 and up). Playback needs no Referer — a bare browser UA is
/// enough — so no headers are attached to the returned sources.
///
/// Attribution: on-device this host is the one whose DNS blackhole removes the
/// `VidAPI` row from PlayTorrio's source sheet and nothing else.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'stream_scraper.dart';

const String vidApiUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

/// The player origin the API expects as Referer/Origin. It is not the api host.
const String _playerOrigin = 'https://nextgencloudfabric.com';

class VidApiScraper implements StreamScraper {
  VidApiScraper({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 12),
              validateStatus: (_) => true,
              headers: const {'User-Agent': vidApiUserAgent},
            ));

  final Dio _dio;

  static const String apiBase = 'https://streamdata.vaplayer.ru/api.php';

  @override
  String get id => 'vidapi';

  @override
  String get label => 'VidAPI';

  /// Keyed on imdb id, so the caller must resolve it before scraping.
  @override
  bool get needsImdb => true;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final imdb = request.imdbId;
    if (imdb == null || !imdb.startsWith('tt')) {
      log('vidapi: no imdb id for ${request.tmdbId}');
      return const [];
    }

    final tv = request.isTv;
    final season = request.season ?? 1;
    final episode = request.episode ?? 1;
    final referer = tv
        ? '$_playerOrigin/embed/tv/$imdb/$season/$episode'
        : '$_playerOrigin/embed/movie/$imdb';

    try {
      final res = await _dio.get<Map<String, dynamic>>(
        apiBase,
        queryParameters: {
          'imdb': imdb,
          'type': tv ? 'tv' : 'movie',
          if (tv) 'season': '$season',
          if (tv) 'episode': '$episode',
        },
        options: Options(headers: {
          'Referer': referer,
          'Origin': _playerOrigin,
        }),
      );

      final data = res.data?['data'];
      final urls = (data?['stream_urls'] as List?)
              ?.whereType<String>()
              .where((u) => u.trim().isNotEmpty)
              .toList() ??
          const <String>[];
      if (urls.isEmpty) {
        log('vidapi: no streams for $imdb (${res.statusCode})');
        return const [];
      }

      final quality = _qualityOf(data?['file_name']?.toString());
      final title = quality == null ? 'HLS' : 'HLS · $quality';
      log('vidapi: ${urls.length} stream(s) for $imdb');
      return [
        for (final url in urls)
          ScrapedSource(provider: label, title: title, url: url),
      ];
    } catch (e) {
      log('vidapi: scrape failed: $e');
      return const [];
    }
  }

  /// The API returns a release name (`…2160p.WEB…`); lift the resolution out of
  /// it so the menu can show a badge instead of a filename.
  static String? _qualityOf(String? fileName) {
    if (fileName == null || fileName.isEmpty) return null;
    final match = RegExp(r'(\d{3,4}p)').firstMatch(fileName);
    if (match != null) return match.group(1);
    if (RegExp(r'\b(4k|uhd)\b', caseSensitive: false).hasMatch(fileName)) {
      return '4K';
    }
    return null;
  }
}
