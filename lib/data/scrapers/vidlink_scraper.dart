/// VidLink (`vidlink.pro`) — one token, then one or two JSON answers.
///
/// ```text
/// GET https://enc-dec.app/api/enc-vidlink?text={tmdb}
///     → {"status":200,"result":<token>}
/// GET https://vidlink.pro/api/b/movie/{token}
/// GET https://vidlink.pro/api/b/tv/{token}/{s}/{e}
///     → {"stream":{"playlist":…,"type"|"deliveryType","playbackMetadata":…,
///                   "playlistHeaders"?, "qualities"?:{…}}}
/// ```
///
/// The second request (`?multiLang=0`) is only sent when the first yields
/// nothing — the site rate-limits (Cloudflare 1015) after ~10 requests, and
/// a 429 means "stop asking", not "try harder".
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

/// Request headers for both the token call and the playlist answer.
const _vidlinkRequestHeaders = {
  'User-Agent': kScraperUserAgent,
  'Origin': VidlinkScraper._origin,
  'Referer': '${VidlinkScraper._base}/',
};

/// One playable rendition out of a VidLink `stream` answer. Kept separate so
/// fixtures can pin the request/429 logic without a socket.
class VidlinkRendition {
  const VidlinkRendition({
    required this.url,
    required this.quality,
    required this.kind,
    required this.headers,
  });

  final String url;
  final String quality;
  final String kind;
  final Map<String, String> headers;
}

class VidlinkScraper implements StreamScraper {
  VidlinkScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidlink.pro';
  static const _origin = _base;

  @override
  String get id => 'vidlink';

  @override
  String get label => 'VidLink';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final token = await _token(request.tmdbId);
      if (token.isEmpty) return const [];
      final basePath = request.isTv
          ? '$_base/api/b/tv/$token/${request.season ?? 1}/${request.episode ?? 1}'
          : '$_base/api/b/movie/$token';
      for (final url in [basePath, '$basePath?multiLang=0']) {
        final res =
            await getRaw(_dio, url, headers: _vidlinkRequestHeaders);
        if (res == null) continue;
        // Shut out: asking again only makes it last longer.
        if (res.status == 429) {
          log('scraper vidlink: rate-limited, stopping');
          return const [];
        }
        if (res.status < 200 || res.status >= 300 || res.body.isEmpty) {
          continue;
        }
        final out = parseVidlinkAnswer(res.body);
        if (out.isNotEmpty) return out;
      }
      return const [];
    } catch (e) {
      log('scraper vidlink: $e');
      return const [];
    }
  }

  Future<String> _token(int tmdbId) async {
    final data = await fetchDynamic(
      _dio,
      'https://enc-dec.app/api/enc-vidlink?text=$tmdbId',
    );
    if (data is Map &&
        data['status'] == 200 &&
        data['result'] is String) {
      return data['result'] as String;
    }
    return '';
  }
}

/// Pure parser for one `{"stream": …}` body. Returns playlist first, then the
/// per-quality file URLs best-first (`1080, 720, 480, 360`, then the rest).
List<ScrapedSource> parseVidlinkAnswer(String body) {
  dynamic data;
  try {
    data = jsonDecode(body);
  } catch (_) {
    return const [];
  }
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final r in parseVidlinkStream(dig(data, ['stream']))) {
    if (!seen.add(r.url)) continue;
    out.add(ScrapedSource(
      provider: 'VidLink',
      title: r.quality,
      url: r.url,
      headers: r.headers,
    ));
  }
  return out;
}

/// Pure parser for the `stream` object itself, without the HTTP envelope.
List<VidlinkRendition> parseVidlinkStream(dynamic stream) {
  if (stream is! Map) return const [];
  final out = <VidlinkRendition>[];

  String? str(dynamic v) => v is String && v.isNotEmpty ? v : null;
  final playlist = str(stream['playlist']);
  if (playlist != null) {
    final type = '${stream['type'] ?? stream['deliveryType'] ?? ''}';
    final isDash = type == 'dash' || playlist.contains('.mpd');
    var quality = 'Auto';
    final res0 = dig(stream, ['playbackMetadata', 'resolutions', 0]);
    if (res0 is num) quality = '${res0.toInt()}p';
    final headers = Map<String, String>.from(_vidlinkRequestHeaders);
    final extra = stream['playlistHeaders'];
    if (extra is Map) {
      for (final e in extra.entries) {
        headers['${e.key}'] = '${e.value}';
      }
    }
    out.add(VidlinkRendition(
      url: playlist,
      quality: isDash ? 'DASH · $quality' : 'HLS · $quality',
      kind: isDash ? 'dash' : 'hls',
      headers: headers,
    ));
  }

  final qualities = stream['qualities'];
  if (qualities is Map) {
    final keys = <String>[
      '1080',
      '720',
      '480',
      '360',
      for (final k in qualities.keys) '$k',
    ];
    final seenQ = <String>{};
    for (final qKey in keys) {
      if (!seenQ.add(qKey)) continue;
      final q = qualities[qKey];
      if (q is! Map) continue;
      final url = str(q['url']);
      if (url == null) continue;
      // The file CDN rejects browser user agents (428) and Referers (429):
      // a plain player UA and nothing else.
      final headers = <String, String>{'User-Agent': 'libmpv'};
      final extra = q['headers'];
      if (extra is Map) {
        for (final e in extra.entries) {
          headers['${e.key}'] = '${e.value}';
        }
      }
      out.add(VidlinkRendition(
        url: url,
        quality: '${qKey}p',
        kind: '${q['type'] ?? 'mp4'}',
        headers: headers,
      ));
    }
  }
  return out;
}
