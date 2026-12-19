/// NetPlayz — same film API family as Castle, different host and key.
///
/// ```text
/// GET {api}/film-api/v2.1.2/movie/searchByKeyword?keyword={title+}&…
///     → AES-CBC(blob), key = "fJATm*kgfJT!BgJB" (key == IV)
/// GET {api}/film-api/v2.1.2/movie?movieId=&…
///     → episodes → videos (free first, best resolution) + tracks
/// POST {api}/film-api/v2.0.7/movie/getVideo2?…  {…languageId…}
///     → {"data":{"videoUrl":…}}
/// ```
///
/// Search matches exact title (lowercased), else the first row of the right
/// `movieType` (`2` = movie, so TV wants `!= 2`). The preferred language track
/// is `languageId == 1003`, else the first track. One row out, not a menu.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class NetplayzScraper implements StreamScraper {
  NetplayzScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _apiBase = 'https://api.hwnou.com';
  static const _package = 'com.external.castle';

  /// Fixed service key (doubles as IV). Required by the endpoint.
  static final Uint8List _key = Uint8List.fromList(
    utf8.encode('fJATm*kgfJT!BgJB'),
  );

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': 'https://thugtv.online/',
    'Origin': 'https://thugtv.online',
  };

  @override
  String get id => 'netplayz';

  @override
  String get label => 'NetPlayz';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final keyword = netplayzKeyword(meta.title);
      final search = await _call(
        '$_apiBase/film-api/v2.1.2/movie/searchByKeyword?keyword=$keyword'
        '&page=1&size=20&mode=1&secure=0&channel=IndiaA&appMarket=GuanWang'
        '&packageName=$_package&clientType=1',
      );
      if (search == null) return const [];
      final rows = dig(search, ['data', 'rows']);
      if (rows is! List) return const [];
      final match = pickNetplayzMatch(
        rows,
        title: meta.title,
        isTv: request.isTv,
      );
      if (match == null || match['id'] == null) return const [];
      final details = await _call(
        '$_apiBase/film-api/v2.1.2/movie?movieId=${match['id']}'
        '&packageName=$_package&clientType=1',
      );
      if (details == null) return const [];
      final episode = pickNetplayzEpisode(
        dig(details, ['data', 'episodes']),
        request.isTv ? (request.episode ?? 1) : null,
      );
      if (episode == null || episode['id'] == null) return const [];
      final video = pickNetplayzVideo(episode['videos']);
      if (video == null) return const [];
      final track = pickNetplayzTrack(episode['tracks']);
      final body = jsonEncode({
        'appMarket': 'GuanWang',
        'woolUser': 'false',
        'isp': 'Android',
        'useVipCdn': 'false',
        'movieId': match['id'],
        'episodeId': episode['id'],
        'isNewUser': 'true',
        'resolution': video['resolution'],
        'mode': '1',
        'clientType': '1',
        'apkSignKey': 'ED0955EB04E67A1D9F3305B95454FED485261475',
        'androidVersion': '11',
        'networkType': 'NETWORK_WIFI',
        'packageName': _package,
        'languageId': track is Map ? track['languageId'] : null,
      });
      final res = await postText(
        _dio,
        '$_apiBase/film-api/v2.0.7/movie/getVideo2?clientType=1'
        '&packageName=PKG&channel=CHANNEL&lang=en-US',
        body: body,
        headers: const {
          'Accept': '*/*',
          'Accept-Language': 'en-US,en;q=0.9',
          'User-Agent': 'okhttp/3.2.0',
          'Content-Type': 'application/json;charset=utf-8',
        },
      );
      if (res == null || res.status >= 300 || res.body.isEmpty) {
        return const [];
      }
      dynamic stream;
      try {
        stream = await netplayzDecrypt(res.body);
      } catch (e) {
        log('scraper netplayz: stream decrypt failed: $e');
        return const [];
      }
      final videoUrl = dig(stream, ['data', 'videoUrl']);
      if (videoUrl is! String || videoUrl.isEmpty) return const [];
      final quality =
          '${video['resolutionDescription'] ?? (video['resolution'] != null ? '${video['resolution']}p' : 'Auto')}';
      return [
        ScrapedSource(
          provider: 'NetPlayz',
          title: quality,
          url: videoUrl,
          headers: _playbackHeaders,
        ),
      ];
    } catch (e) {
      log('scraper netplayz: $e');
      return const [];
    }
  }

  /// GET → decrypted JSON, or null. POST variant below for the video call.
  Future<dynamic> _call(String url) async {
    final res = await getRaw(
      _dio,
      url,
      headers: const {
        'Accept': '*/*',
        'Accept-Language': 'en-US,en;q=0.9',
        'User-Agent': 'okhttp/3.2.0',
      },
    );
    if (res == null || res.status >= 300 || res.body.isEmpty) return null;
    try {
      return await netplayzDecrypt(res.body);
    } catch (e) {
      log('scraper netplayz: decrypt failed: $e');
      return null;
    }
  }
}

/// Lowercased title with spaces as `+`, URL-encoded — the search keyword shape.
String netplayzKeyword(String title) =>
    Uri.encodeComponent(title.toLowerCase().replaceAll(' ', '+'));

/// Decrypt one API blob: base64 → AES-CBC(key, key) → long-id quoting → JSON.
/// Async for the yielding decrypt (see aesCbcDecryptAsync).
Future<dynamic> netplayzDecrypt(String body) async {
  final text = utf8
      .decode(
        await aesCbcDecryptAsync(
          NetplayzScraper._key,
          NetplayzScraper._key,
          decodeB64(body.trim()),
        ),
      )
      .trim();
  final quoted = text.replaceAllMapped(
    RegExp(r'(?<=[:,[]\s*)(\d{16,})(?=\s*[,}\]])'),
    (m) => '"${m[1]}"',
  );
  return jsonDecode(quoted);
}

/// Exact title match (lowercased) among rows of the right `movieType`
/// (`2` = movie), else the first such row.
Map<String, dynamic>? pickNetplayzMatch(
  List rows, {
  required String title,
  required bool isTv,
}) {
  final lower = title.toLowerCase();
  final candidates = [
    for (final r in rows)
      if (r is Map && (dig(r, ['movieType']) == 2) == !isTv)
        r.cast<String, dynamic>(),
  ];
  if (candidates.isEmpty) return null;
  for (final c in candidates) {
    if ('${c['title'] ?? ''}'.toLowerCase() == lower) return c;
  }
  return candidates.first;
}

/// The episode for [episodeNum] (TV), else the first episode.
Map<String, dynamic>? pickNetplayzEpisode(dynamic episodes, int? episodeNum) {
  if (episodes is! List || episodes.isEmpty) return null;
  if (episodeNum != null) {
    for (final e in episodes) {
      if (e is Map && num.tryParse('${dig(e, ['number'])}') == episodeNum) {
        return e.cast<String, dynamic>();
      }
    }
  }
  for (final e in episodes) {
    if (e is Map) return e.cast<String, dynamic>();
  }
  return null;
}

/// Best free video (`premiumProPermission == false` first), best resolution.
Map<String, dynamic>? pickNetplayzVideo(dynamic videos) {
  if (videos is! List || videos.isEmpty) return null;
  final rows = [
    for (final v in videos)
      if (v != null) v,
  ];
  if (rows.isEmpty) return null;
  rows.sort((a, b) {
    final aFree = a is Map && a['premiumProPermission'] == false ? 0 : 1;
    final bFree = b is Map && b['premiumProPermission'] == false ? 0 : 1;
    if (aFree != bFree) return aFree - bFree;
    final ar = a is Map ? (a['resolution'] as num?) ?? 0 : 0;
    final br = b is Map ? (b['resolution'] as num?) ?? 0 : 0;
    return br.compareTo(ar);
  });
  final best = rows.first;
  return best is Map ? best.cast<String, dynamic>() : null;
}

/// Preferred language track (`languageId == 1003`), else the first.
dynamic pickNetplayzTrack(dynamic tracks) {
  if (tracks is! List || tracks.isEmpty) return null;
  for (final t in tracks) {
    if (t is Map && dig(t, ['languageId']) == 1003) return t;
  }
  return tracks.first;
}
