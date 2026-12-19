/// Castle — the Castle app's film API, answered in AES-128-CBC.
///
/// ```text
/// GET {api}/v0.1/system/getSecurityKey/1?channel=&clientType=&lang=
///     → {"code":200,"data":<base64 key material>}
/// GET {api}/film-api/v1.1.0/movie/searchByKeyword?…&keyword={title year}
///     → {"data": "<aes blob>"} | {"data": {…rows…}}
/// GET {api}/film-api/v1.1/movie?…&movieId=
///     → seasons/episodes/tracks
/// GET {api}/film-api/v1.9.1/movie/getVideo?…&episodeId&languageId
///     → per-language individual video (preferred)
/// POST {api}/film-api/v2.0.1/movie/getVideo2?…  {…apk sign…}
///     → shared fallback video
/// ```
///
/// Blobs decrypt with `AES-CBC(key, key)` where the key is the first 16 bytes
/// of `base64(securityKey) + "T!BgJB"`. Long ids arrive unquoted, so they are
/// quoted before JSON parsing. The title comes from the TMDB proxy — the
/// direct TMDB API needs an app key the scrapers must not carry.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

/// One playable Castle video, before it becomes a row.
class CastleVideo {
  const CastleVideo({
    required this.name,
    required this.url,
    required this.quality,
    this.audio,
  });

  final String name;
  final String url;
  final String quality;
  final String? audio;
}

class CastleScraper implements StreamScraper {
  CastleScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _apiBase = 'https://api.hlowb.com';
  static const _package = 'com.external.castle';
  static const _channel = 'IndiaA';
  static const _clientType = '1';
  static const _lang = 'en-US';

  /// Client identifier the video endpoints require on every call.
  static const _apkSignKey = 'ED0955EB04E67A1D9F3305B95454FED485261475';

  static const _requestHeaders = {
    'User-Agent': 'okhttp/4.9.3',
    'Accept': 'application/json',
    'Accept-Language': 'en-US,en;q=0.9',
    'Referer': _apiBase,
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Accept':
        'video/webm,video/ogg,video/*;q=0.9,application/ogg;q=0.7,'
        'audio/*;q=0.6,*/*;q=0.5',
    'Accept-Language': 'en-US,en;q=0.9',
  };

  @override
  String get id => 'castle';

  @override
  String get label => 'Castle';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
      if (meta.title.isEmpty) return const [];
      final securityKey = await _securityKey();
      if (securityKey.isEmpty) return const [];

      Future<String> call(
        String url, {
        String method = 'GET',
        Object? body,
        Map<String, String>? headers,
      }) async {
        final res = method == 'POST'
            ? await postText(
                _dio,
                url,
                body: body,
                headers: {..._requestHeaders, ...?headers},
              )
            : await getRaw(_dio, url, headers: _requestHeaders);
        if (res == null || res.status < 200 || res.status >= 300) {
          throw StateError('castle HTTP ${res?.status} for $url');
        }
        return res.body;
      }

      final term = meta.year.isNotEmpty
          ? '${meta.title} ${meta.year}'
          : meta.title;
      final searchParams = {
        'channel': _channel,
        'clientType': _clientType,
        'keyword': term,
        'lang': _lang,
        'mode': '1',
        'packageName': _package,
        'page': '1',
        'size': '30',
      };
      final search = await decryptCastlePayload(
        await call(
          '$_apiBase/film-api/v1.1.0/movie/searchByKeyword?'
          '${Uri(queryParameters: searchParams).query}',
        ),
        securityKey,
      );
      final movieId = pickCastleMovie(
        dataBlock(search)['rows'],
        title: meta.title,
      );
      if (movieId.isEmpty) return const [];

      Future<dynamic> details(String id) => call(
        '$_apiBase/film-api/v1.1/movie?channel=$_channel'
        '&clientType=$_clientType&lang=$_lang&movieId=$id'
        '&packageName=$_package',
      ).then((body) => decryptCastlePayload(body, securityKey));

      var det = await details(movieId);
      var resolvedMovieId = movieId;
      if (request.isTv) {
        final seasons = dataBlock(det)['seasons'];
        final season = seasons is List
            ? seasons.cast<dynamic>().firstWhere(
                (s) => s is Map && dig(s, ['number']) == (request.season ?? 1),
                orElse: () => null,
              )
            : null;
        if (season is Map &&
            season['movieId'] != null &&
            '${season['movieId']}' != movieId) {
          resolvedMovieId = '${season['movieId']}';
          det = await details(resolvedMovieId);
        }
      }
      final episodes = dataBlock(det)['episodes'];
      if (episodes is! List || episodes.isEmpty) return const [];
      final wanted = request.isTv ? (request.episode ?? 1) : null;
      Map<String, dynamic>? episode;
      if (wanted != null) {
        for (final e in episodes) {
          if (e is Map && dig(e, ['number']) == wanted) {
            episode = e.cast<String, dynamic>();
            break;
          }
        }
      }
      episode ??= (episodes.firstWhere(
        (e) => e is Map,
        orElse: () => null,
      ) as Map?)?.cast<String, dynamic>();
      if (episode == null || episode['id'] == null) return const [];
      final episodeId = '${episode['id']}';

      final tracks = episode['tracks'];
      var videos = <CastleVideo>[];
      if (tracks is List) {
        for (var i = 0; i < tracks.length; i++) {
          final t = tracks[i];
          if (t is! Map) continue;
          if (!truthy(t['existIndividualVideo']) || t['languageId'] == null) {
            continue;
          }
          try {
            final langName =
                '${t['languageName'] ?? t['abbreviate'] ?? 'Lang${i + 1}'}';
            final params = {
              'apkSignKey': _apkSignKey,
              'channel': _channel,
              'clientType': _clientType,
              'episodeId': episodeId,
              'lang': _lang,
              'languageId': '${t['languageId']}',
              'mode': '1',
              'movieId': resolvedMovieId,
              'packageName': _package,
              'resolution': '2',
            };
            final body = await call(
              '$_apiBase/film-api/v1.9.1/movie/getVideo?'
              '${Uri(queryParameters: params).query}',
            );
            videos.addAll(
              processCastleVideos(
                await decryptCastlePayload(body, securityKey),
                '[$langName]',
                audio: t['languageName'] is String
                    ? audioLabel(t['languageName'])
                    : null,
              ),
            );
          } catch (e) {
            log('scraper castle: track failed: $e');
          }
        }
      }
      if (videos.isEmpty) {
        final body = jsonEncode({
          'mode': '1',
          'appMarket': 'GuanWang',
          'clientType': '1',
          'woolUser': 'false',
          'apkSignKey': _apkSignKey,
          'androidVersion': '13',
          'movieId': resolvedMovieId,
          'episodeId': episodeId,
          'isNewUser': 'true',
          'resolution': '2',
          'packageName': _package,
        });
        final res = await call(
          '$_apiBase/film-api/v2.0.1/movie/getVideo2?clientType=$_clientType'
          '&packageName=$_package&channel=$_channel&lang=$_lang',
          method: 'POST',
          body: body,
          headers: const {'Content-Type': 'application/json'},
        );
        videos = processCastleVideos(
          await decryptCastlePayload(res, securityKey),
          '[Shared]',
        );
      }
      videos.sort(
        (a, b) => castleQualityValue(b.quality) - castleQualityValue(a.quality),
      );
      final out = <ScrapedSource>[];
      final seen = <String>{};
      for (final v in videos) {
        if (v.url.isEmpty || !seen.add(v.url)) continue;
        out.add(
          ScrapedSource(
            provider: 'Castle',
            title: [
              v.name,
              v.quality,
              if (v.audio != null) v.audio,
            ].join(' · '),
            url: v.url,
            headers: _playbackHeaders,
          ),
        );
      }
      return out;
    } catch (e) {
      log('scraper castle: $e');
      return const [];
    }
  }

  Future<String> _securityKey() async {
    final res = await getRaw(
      _dio,
      '$_apiBase/v0.1/system/getSecurityKey/1'
      '?channel=$_channel&clientType=$_clientType&lang=$_lang',
      headers: _requestHeaders,
    );
    if (res == null || res.status < 200 || res.status >= 300) return '';
    try {
      final data = jsonDecode(res.body);
      if (data is Map && data['code'] == 200 && data['data'] != null) {
        return '${data['data']}';
      }
    } catch (_) {}
    return '';
  }
}

/// The `data` envelope, or the object itself when it already is one.
Map<String, dynamic> dataBlock(dynamic o) {
  if (o is Map && o['data'] is Map) {
    return (o['data'] as Map).cast<String, dynamic>();
  }
  if (o is Map) return o.cast<String, dynamic>();
  return const {};
}

/// Derive the 16-byte AES key from the security key material.
Uint8List deriveCastleKey(String securityKey) {
  final material = [...decodeB64(securityKey), ...utf8.encode('T!BgJB')];
  while (material.length < 16) {
    material.add(0);
  }
  return Uint8List.fromList(material.take(16).toList());
}

/// Quote long ids (they arrive unquoted past JS safe-integer range), then
/// parse. Accepts the `{"data": "<blob>"}` envelope or a bare blob.
/// Async: the CBC decrypt yields periodically (see aesCbcDecryptAsync) so a
/// large catalogue answer can't stall the UI isolate.
Future<dynamic> decryptCastlePayload(String text, String securityKey) async {
  var cipher = text.trim();
  if (cipher.isEmpty) throw const FormatException('castle: empty response');
  try {
    final wrapped = jsonDecode(cipher);
    if (wrapped is Map && wrapped['data'] is String) {
      cipher = (wrapped['data'] as String).trim();
    }
  } catch (_) {}
  final plain = utf8.decode(
    await aesCbcDecryptAsync(
      deriveCastleKey(securityKey),
      deriveCastleKey(securityKey),
      decodeB64(cipher),
    ),
    allowMalformed: true,
  );
  final quoted = plain.replaceAllMapped(
    RegExp(r':(\s*)(-?\d{16,})(\s*[,}\]])'),
    (m) => ':${m[1]}"${m[2]}"${m[3]}',
  );
  return jsonDecode(quoted);
}

/// Title match (either direction contains), else the first row with an id.
String pickCastleMovie(dynamic rows, {required String title}) {
  if (rows is! List || rows.isEmpty) return '';
  final want = title.toLowerCase();
  String? idOf(dynamic item) {
    if (item is! Map) return null;
    for (final k in ['id', 'redirectId', 'redirectIdStr']) {
      final v = item[k];
      if (v != null && '$v'.isNotEmpty) return '$v';
    }
    return null;
  }

  for (final item in rows) {
    if (item is! Map) continue;
    final name = '${item['title'] ?? item['name'] ?? ''}'.toLowerCase();
    if (name.isNotEmpty && (name.contains(want) || want.contains(name))) {
      final id = idOf(item);
      if (id != null) return id;
    }
  }
  for (final item in rows) {
    final id = idOf(item);
    if (id != null) return id;
  }
  return '';
}

/// Comparable quality number out of labels like `FHD 1080p`, `HD`, `4K`.
int castleQualityValue(String? quality) {
  if (quality == null || quality.isEmpty) return 0;
  var s = quality.toLowerCase().trim();
  // A bare `4K` badge carries no number — rank it before stripping prefixes.
  if (s == '4k' || s == '2160' || s == '2160p') return 2160;
  s = s.replaceFirst(RegExp(r'^(sd|hd|fhd|uhd|4k)\s*'), '');
  if (s == '2160') return 2160;
  s = s.replaceFirst(RegExp(r'p$'), '').trim();
  return int.tryParse(RegExp(r'^-?\d+').stringMatch(s) ?? '') ?? 0;
}

/// Flatten a decrypted video block into playable rows: the `videos` list when
/// present, else the single `videoUrl`.
List<CastleVideo> processCastleVideos(
  dynamic videoData,
  String langInfo, {
  String? audio,
}) {
  final data = dataBlock(videoData);
  final videoUrl = data['videoUrl'];
  if (videoUrl == null || '$videoUrl'.isEmpty) return const [];
  const fallbackQuality = '720p';
  const qualityMap = {1: '480p', 2: '720p', 3: '1080p'};
  if (data['videos'] is List) {
    return [
      for (final v in (data['videos'] as List))
        if (v is Map)
          CastleVideo(
            name: 'Castle $langInfo',
            url: '${v['url'] ?? videoUrl}',
            quality:
                '${v['resolutionDescription'] ?? v['resolution'] ?? qualityMap[2]}'
                    .replaceFirst(
                      RegExp(r'^(SD|HD|FHD)\s+', caseSensitive: false),
                      '',
                    ),
            audio: audio,
          ),
    ];
  }
  return [
    CastleVideo(
      name: 'Castle $langInfo',
      url: '$videoUrl',
      quality: qualityMap[2] ?? fallbackQuality,
      audio: audio,
    ),
  ];
}
