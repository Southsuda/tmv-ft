/// Expands an HLS master playlist into its variants.
///
/// This is the other half of what makes PlayTorrio's source list long: it does
/// not ship one row per provider, it ships one row per *rendition*. A single
/// `master.m3u8` usually carries four to eight `#EXT-X-STREAM-INF` entries
/// (1080p/720p/480p, sometimes separate bitrate ladders), and each of those is
/// an independently playable media playlist.
///
/// The player already handles a media playlist URL, so splitting a master costs
/// one extra request and yields several more sources with honest labels.
library;

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'stream_scraper.dart';

class HlsVariant {
  const HlsVariant({required this.url, this.height, this.bandwidth});

  final String url;
  final int? height;
  final int? bandwidth;

  /// `1080p · 5.2 Mbps`, or just the bitrate when the playlist states no size.
  String get label {
    final parts = <String>[];
    if (height != null) parts.add('${height}p');
    if (bandwidth != null) {
      parts.add('${(bandwidth! / 1000000).toStringAsFixed(1)} Mbps');
    }
    return parts.isEmpty ? 'variant' : parts.join(' · ');
  }
}

/// Pure parser: fixture-testable without a socket.
List<HlsVariant> parseHlsMaster(String body, Uri base) {
  if (!body.contains('#EXTM3U')) return const [];
  final lines = body.split(RegExp(r'\r?\n'));
  final variants = <HlsVariant>[];
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i].trim();
    if (!line.startsWith('#EXT-X-STREAM-INF:')) continue;

    // The URI is the next line that is neither blank nor a tag.
    String? uri;
    for (var j = i + 1; j < lines.length; j++) {
      final candidate = lines[j].trim();
      if (candidate.isEmpty) continue;
      if (candidate.startsWith('#')) break;
      uri = candidate;
      break;
    }
    if (uri == null) continue;

    final attrs = line.substring('#EXT-X-STREAM-INF:'.length);
    final height = RegExp(r'RESOLUTION=\d+x(\d+)').firstMatch(attrs);
    final bandwidth = RegExp(r'BANDWIDTH=(\d+)').firstMatch(attrs);

    variants.add(HlsVariant(
      url: base.resolve(uri).toString(),
      height: height == null ? null : int.tryParse(height.group(1)!),
      bandwidth:
          bandwidth == null ? null : int.tryParse(bandwidth.group(1)!),
    ));
  }
  return variants;
}

/// Fetches masters and returns one [ScrapedSource] per rendition.
class HlsExpander {
  HlsExpander({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 8),
              headers: const {
                'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 8) '
                    'AppleWebKit/537.36 (KHTML, like Gecko) '
                    'Chrome/131.0.0.0 Mobile Safari/537.36',
                'Accept': '*/*',
              },
            ));

  final Dio _dio;

  /// Expands at most [maxMasters] playlists and [maxVariants] renditions each,
  /// so a title with ten HLS sources cannot turn into a hundred-row picker.
  Future<List<ScrapedSource>> expandAll(
    List<ScrapedSource> sources, {
    int maxMasters = 6,
    int maxVariants = 6,
  }) async {
    final masters = sources
        .where((s) => s.url.contains('.m3u8'))
        .take(maxMasters)
        .toList();
    if (masters.isEmpty) return const [];

    final out = <ScrapedSource>[];
    for (final master in masters) {
      try {
        final res = await _dio.get<String>(
          master.url,
          options: Options(responseType: ResponseType.plain),
        );
        final body = res.data ?? '';
        final variants = parseHlsMaster(body, Uri.parse(master.url))
            .take(maxVariants)
            .toList();
        if (variants.isEmpty) continue;
        for (final v in variants) {
          out.add(ScrapedSource(
            provider: '${master.provider} · HLS',
            title: '${master.title} — ${v.label}',
            url: v.url,
            headers: master.headers,
          ));
        }
        log('hls: ${master.provider} master → ${variants.length} rendition(s)');
      } catch (e) {
        log('hls: could not expand ${master.provider}: $e');
      }
    }
    return out;
  }
}
