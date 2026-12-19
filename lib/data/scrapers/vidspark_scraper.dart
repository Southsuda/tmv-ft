/// VidSpark — one JSON answer, HLS masters expanded to renditions.
///
/// ```text
/// GET https://vidspark.to/api/vidora/v1/movie/{tmdb}
/// GET https://vidspark.to/api/vidora/v1/tv/{tmdb}/{s}/{e}
///     headers: Referer <watch page>, x-player-key <service key>
///     → {"result":…, "sources":[{"url","source","quality","type"}]}
/// ```
///
/// Masters expand to one row per variant (resolution as quality); plain files
/// stay one row.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

/// One variant out of an HLS master playlist.
class HlsVariant {
  const HlsVariant({required this.url, required this.quality});

  final String url;
  final String quality;
}

class VidsparkScraper implements StreamScraper {
  VidsparkScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidspark.to';

  /// Service key the API requires on every call.
  static const _playerKey =
      '3a67e8866ae1d2bb9e81fe7f73315a56eb3bdf5e3e755c7554c8be6910aa6b13';

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'vidspark';

  @override
  String get label => 'VidSpark';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final target = request.isTv
          ? '$_base/api/vidora/v1/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '$_base/api/vidora/v1/movie/${request.tmdbId}';
      final referer = request.isTv
          ? '$_base/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '$_base/movie/${request.tmdbId}';
      final data = await fetchDynamic(
        _dio,
        target,
        headers: {
          'User-Agent': kScraperUserAgent,
          'Accept': 'application/json, text/plain, */*',
          'Referer': referer,
          'Origin': _base,
          'x-player-key': _playerKey,
        },
      );
      final sources = dig(data, ['sources']);
      if (!truthy(dig(data, ['result'])) ||
          sources is! List ||
          sources.isEmpty) {
        return const [];
      }
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final item in sources) {
        if (item is! Map) continue;
        final url = dig(item, ['url']);
        if (url is! String || !url.startsWith('http')) continue;
        final src = item['source'];
        final label = src is String && src.isNotEmpty
            ? src[0].toUpperCase() + src.substring(1)
            : 'Direct';
        if (url.contains('.m3u8')) {
          for (final v in await _variants(url)) {
            if (!seen.add(v.url)) continue;
            out.add(ScrapedSource(
              provider: 'VidSpark · $label (${v.quality})',
              title: v.quality,
              url: v.url,
              headers: _playbackHeaders,
            ));
          }
        }
        if (seen.add(url)) {
          out.add(ScrapedSource(
            provider: 'VidSpark · $label',
            title: _normQuality(item['quality']),
            url: url,
            headers: _playbackHeaders,
          ));
        }
      }
      out.sort((a, b) =>
          _qualityWeight(b.title) - _qualityWeight(a.title));
      return out;
    } catch (e) {
      log('scraper vidspark: $e');
      return const [];
    }
  }

  Future<List<HlsVariant>> _variants(String master) async {
    try {
      final text = await fetchText(_dio, master,
          headers: _playbackHeaders,
          timeout: const Duration(seconds: 5));
      if (text == null ||
          !text.contains('#EXTM3U') ||
          !text.contains('#EXT-X-STREAM-INF')) {
        return const [];
      }
      return parseHlsVariants(text, master);
    } catch (_) {
      return const [];
    }
  }
}

/// Variants of an HLS master: first non-comment line after each
/// `#EXT-X-STREAM-INF`, resolution height as quality.
List<HlsVariant> parseHlsVariants(String master, String masterUrl) {
  final base = masterUrl.substring(0, masterUrl.lastIndexOf('/') + 1);
  final lines = master.split('\n').map((l) => l.trim()).toList();
  final out = <HlsVariant>[];
  for (var i = 0; i < lines.length; i++) {
    if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
    final m = RegExp(r'RESOLUTION=\d+x(\d+)', caseSensitive: false)
        .firstMatch(lines[i]);
    final next = i + 1 < lines.length ? lines[i + 1] : '';
    if (next.isEmpty || next.startsWith('#')) continue;
    out.add(HlsVariant(
      url: next.startsWith('http') ? next : '$base$next',
      quality: m == null ? 'Auto' : '${m[1]}p',
    ));
  }
  return out;
}

/// Bare numbers gain their `p`; everything else passes through.
String _normQuality(dynamic q) {
  if (!truthy(q)) return 'Auto';
  final s = '$q'.trim();
  return RegExp(r'^\d+$').hasMatch(s) ? '${s}p' : s;
}

/// 4K/2160 first, then numeric height.
int _qualityWeight(String quality) {
  final s = quality.toLowerCase();
  if (s.contains('4k') || s.contains('2160')) return 2160;
  final m = RegExp(r'\d+').firstMatch(s);
  return m == null ? 0 : int.parse(m[0]!);
}
