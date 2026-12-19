/// Watchout — a static HLS map on GitHub, no lookup at all.
///
/// ```text
/// GET https://raw.githubusercontent.com/Watchout2025/api/refs/heads/main/hls/movie/{tmdb}
///     → the stream URL as plain text
/// GET .../hls/tv/{tmdb}/S{s}.json  (else s{s}.json)
///     → {"{e}": "<url>", …}
/// ```
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class WatchoutScraper implements StreamScraper {
  WatchoutScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _api =
      'https://raw.githubusercontent.com/Watchout2025/api/refs/heads/main/hls/';

  static const _headers = {
    'Origin': 'https://vidout.pages.dev',
    'Referer': 'https://vidout.pages.dev',
  };

  @override
  String get id => 'watchout';

  @override
  String get label => 'Watchout';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      String? streamUrl;
      if (!request.isTv) {
        final data =
            await fetchText(_dio, '${_api}movie/${request.tmdbId}');
        if (data != null && data.contains('://')) streamUrl = data.trim();
      } else {
        var data = await fetchDynamic(
          _dio,
          '${_api}tv/${request.tmdbId}/S${request.season ?? 1}.json',
        );
        data ??= await fetchDynamic(
          _dio,
          '${_api}tv/${request.tmdbId}/s${request.season ?? 1}.json',
        );
        final v = dig(data, ['${request.episode ?? 1}']);
        if (truthy(v)) streamUrl = '$v'.trim();
      }
      if (streamUrl == null || streamUrl.isEmpty) return const [];
      return [
        ScrapedSource(
          provider: 'Watchout',
          title: isWatchoutHls(streamUrl) ? 'HLS' : 'MP4',
          url: streamUrl,
          headers: _headers,
        ),
      ];
    } catch (e) {
      log('scraper watchout: $e');
      return const [];
    }
  }
}

/// The provider's own HLS guess: `.m3u8`/`.txt`/`master`, or anything that is
/// not an `.mp4` file.
bool isWatchoutHls(String url) =>
    url.contains('.m3u8') ||
    url.contains('.txt') ||
    url.contains('master') ||
    !url.contains('.mp4');
