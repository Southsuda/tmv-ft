/// Mapple (`mapple.fun`) — six named servers behind a cookie session and a
/// proof-of-work handshake.
///
/// ```text
/// GET  /                         → session cookies
/// POST /api/ui/session           → {token}
/// POST /api/playback-init        → {token} | {requiresPow:{challenge,…}}
///      solve PoW off-isolate (SHA-256(challenge+nonce), N leading zero bits)
/// POST /api/playback-init  {pow} → {token}
/// POST /api/encrypt              → {url: '/…?…'}
/// GET  /…&requestToken&token     → {data:{stream_url}}
/// ```
///
/// Ported from the VyseTV reference (`mapple.js`), including the six server
/// keys and the desktop playback headers it binds the stream to.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

const _base = 'https://mapple.fun';

/// `flutter test --dart-define=MAPPLE_DEBUG=true` prints every handshake step.
const bool kMappleDebug = bool.fromEnvironment('MAPPLE_DEBUG');

void _d(String m) {
  if (kMappleDebug) {
    // ignore: avoid_print
    print('mapple: $m');
  }
}
const _mobileUA =
    'Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';
const _desktopUA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

const mappleServers = <Map<String, String>>[
  {'name': 'Zeus', 'source': 'mapple'},
  {'name': 'Poseidon', 'source': 's25'},
  {'name': 'Aphrodite', 'source': 's6'},
  {'name': 'Hephaestus', 'source': 's15'},
  {'name': 'Prometheus', 'source': 's10'},
  {'name': 'Atlas', 'source': 's1'},
];

const mapplePlaybackHeaders = {
  'User-Agent': _desktopUA,
  'Origin': _base,
  'Referer': '$_base/',
};

/// Hashes `<challenge><nonce>` up to 20 M times looking for [difficulty]
/// leading zero bits. Runs in its own isolate: this is seconds of hashing.
String? solveMapplePow(String challenge, int difficulty) {
  for (var nonce = 0; nonce < 20000000; nonce++) {
    final h = sha256.convert(utf8.encode('$challenge$nonce')).bytes;
    var bits = difficulty;
    var i = 0;
    while (bits >= 8 && h[i] == 0) {
      bits -= 8;
      i++;
    }
    if (bits <= 0 || (bits < 8 && h[i] >> (8 - bits) == 0)) return '$nonce';
  }
  return null;
}

class _CookieJar {
  final _cookies = <String, String>{};

  void update(List<String>? setCookies) {
    if (setCookies == null) return;
    for (final raw in setCookies) {
      final pair = raw.split(';').first.split('=');
      if (pair.length >= 2) {
        _cookies[pair[0].trim()] = pair.sublist(1).join('=').trim();
      }
    }
  }

  String serialize() =>
      _cookies.entries.map((e) => '${e.key}=${e.value}').join('; ');
}

class MappleScraper implements StreamScraper {
  MappleScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  @override
  String get id => 'mapple';

  @override
  String get label => 'Mapple';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final isTv = request.isTv;
      final type = isTv ? 'tv' : 'movie';
      final tvSlug = isTv ? '${request.season ?? 1}-${request.episode ?? 1}' : '';
      final referer = isTv
          ? '$_base/tv/${request.tmdbId}/${request.season ?? 1}/${request.episode ?? 1}'
          : '$_base/movie/${request.tmdbId}';

      final session = await _createSession(request.tmdbId, type, tvSlug, referer);
      if (session == null) return const [];

      final results = await Future.wait([
        for (final server in mappleServers)
          _fetchServer(server, request.tmdbId, type, tvSlug, session),
      ]);
      final seen = <String>{};
      final out = [
        for (final list in results)
          for (final s in list)
            if (seen.add(s.url)) s,
      ];
      if (out.isNotEmpty) log('scraper mapple: ${out.length} stream(s)');
      return out;
    } catch (e) {
      log('scraper mapple: $e');
      return const [];
    }
  }

  Future<({String requestToken, String playbackToken, _CookieJar jar, String referer})?>
      _createSession(
    int tmdbId,
    String mediaType,
    String tvSlug,
    String referer,
  ) async {
    try {
      final jar = _CookieJar();
      final home = await _fetch('$_base/',
          headers: {'User-Agent': _mobileUA, 'Accept': 'text/html'});
      jar.update(home.setCookies);
      _d('home ${home.status} cookies=${home.setCookies?.length ?? 0}');

      final tokenRes = await _fetch('$_base/api/ui/session',
          method: 'POST',
          headers: {
            'User-Agent': _mobileUA,
            'Accept': '*/*',
            'Origin': _base,
            'Referer': referer,
            'Content-Type': 'application/json',
            'Cookie': jar.serialize(),
          },
          body: '');
      jar.update(tokenRes.setCookies);
      final tokenData = _jsonMap(tokenRes.body);
      _d('session ${tokenRes.status} body=${tokenRes.body.substring(0, tokenRes.body.length.clamp(0, 120))}');
      final requestToken = tokenData?['token'];
      if (requestToken is! String || requestToken.isEmpty) return null;

      final payload = {
        'mediaId': tmdbId,
        'mediaType': mediaType,
        'tv_slug': tvSlug,
        'requestToken': requestToken,
      };

      Future<Map<String, dynamic>?> initPlayback(Map<String, dynamic> body) async {
        final res = await _fetch('$_base/api/playback-init',
            method: 'POST',
            headers: {
              'User-Agent': _mobileUA,
              'Accept': '*/*',
              'Origin': _base,
              'Referer': referer,
              'Content-Type': 'application/json',
              'Cookie': jar.serialize(),
            },
            body: json.encode(body));
        jar.update(res.setCookies);
        return _jsonMap(res.body);
      }

      var result = await initPlayback(payload);
      _d('init keys=${result?.keys.toList()}');
      if (result?['success'] == true && result?['token'] != null) {
        return (
          requestToken: requestToken,
          playbackToken: '${result!['token']}',
          jar: jar,
          referer: referer,
        );
      }

      if (result?['requiresPow'] == true && result?['pow'] is Map) {
        final powData = (result!['pow'] as Map).cast<String, dynamic>();
        final challenge = '${powData['challenge']}';
        final difficulty = (powData['difficulty'] as num?)?.toInt() ?? 18;
        _d('pow difficulty=$difficulty challenge=${challenge.substring(0, challenge.length.clamp(0, 24))}');
        // Inline, not `Isolate.run`: spawning an isolate inside the scraper
        // sandbox failed silently here and cost the whole source. An 18-bit
        // challenge is ~260k hashes (~1 s on a phone).
        final nonce = solveMapplePow(challenge, difficulty);
        _d('nonce=$nonce');
        if (nonce == null) return null;

        result = await initPlayback({
          ...payload,
          'pow': {'challengeId': powData['challengeId'], 'nonce': nonce},
        });
        _d('init2 keys=${result?.keys.toList()} body=${result.toString().substring(0, result.toString().length.clamp(0, 160))}');
        final token = result?['token'];
        if (token != null) {
          return (
            requestToken: requestToken,
            playbackToken: '$token',
            jar: jar,
            referer: referer,
          );
        }
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<List<ScrapedSource>> _fetchServer(
    Map<String, String> server,
    int tmdbId,
    String mediaType,
    String tvSlug,
    ({String requestToken, String playbackToken, _CookieJar jar, String referer})
        session,
  ) async {
    try {
      final sourceKey = server['source']!;
      final jar = session.jar;
      final encryptRes = await _fetch('$_base/api/encrypt',
          method: 'POST',
          headers: {
            'User-Agent': _mobileUA,
            'Accept': '*/*',
            'Origin': _base,
            'Referer': session.referer,
            'Content-Type': 'application/json',
            'Cookie': jar.serialize(),
          },
          body: json.encode({
            'data': {
              'mediaId': tmdbId,
              'mediaType': mediaType,
              'tv_slug': tvSlug,
              'source': sourceKey,
            },
            'endpoint': 'stream-encrypted',
            'requestToken': session.requestToken,
          }));
      jar.update(encryptRes.setCookies);
      final encrypted = _jsonMap(encryptRes.body);
      _d('encrypt ${encryptRes.status} url=${encrypted?['url']}');
      final encryptedUrl = encrypted?['url'];
      if (encryptedUrl is! String) return const [];

      final endpoint = '$_base$encryptedUrl'
          '&requestToken=${Uri.encodeComponent(session.requestToken)}'
          '&token=${Uri.encodeComponent(session.playbackToken)}';
      final streamRes = await _fetch(endpoint, headers: {
        'User-Agent': _mobileUA,
        'Accept': '*/*',
        'Origin': _base,
        'Referer': session.referer,
        'Cookie': jar.serialize(),
      });
      jar.update(streamRes.setCookies);
      final streamData = _jsonMap(streamRes.body);
      _d('stream ${streamRes.status} body=${streamRes.body.substring(0, streamRes.body.length.clamp(0, 120))}');
      final streamUrl = streamData?['data'] is Map
          ? (streamData!['data'] as Map)['stream_url']
          : null;
      if (streamUrl is! String ||
          streamUrl.isEmpty ||
          streamUrl.contains('playback-unavailable')) {
        return const [];
      }

      final variants = await _parseMaster(streamUrl);
      if (variants != null && variants.isNotEmpty) {
        return [
          for (final v in variants)
            ScrapedSource(
              provider: 'Mapple',
              title: '${v['quality']} · ${server['name']}',
              url: v['url']!,
              headers: mapplePlaybackHeaders,
            ),
        ];
      }
      return [
        ScrapedSource(
          provider: 'Mapple',
          title: 'Auto · ${server['name']}',
          url: streamUrl,
          headers: mapplePlaybackHeaders,
        ),
      ];
    } catch (_) {
      return const [];
    }
  }

  Future<List<Map<String, String>>?> _parseMaster(String playlistUrl) async {
    try {
      final res = await getRaw(_dio, playlistUrl,
          headers: mapplePlaybackHeaders,
          timeout: const Duration(seconds: 5));
      if (res == null || res.status >= 300) return null;
      if (!res.body.contains('#EXT-X-STREAM-INF')) return null;
      final variants = <Map<String, String>>[];
      var quality = '1080p';
      for (final rawLine in const LineSplitter().convert(res.body)) {
        final line = rawLine.trim();
        if (line.startsWith('#EXT-X-STREAM-INF')) {
          final m = RegExp(r'RESOLUTION=\d+x(\d+)', caseSensitive: false)
              .firstMatch(line);
          if (m != null) quality = '${m[1]}p';
        } else if (line.isNotEmpty && !line.startsWith('#')) {
          variants.add({'url': _resolvePlaylistUrl(line, playlistUrl), 'quality': quality});
          quality = '1080p';
        }
      }
      return variants.isEmpty ? null : variants;
    } catch (_) {
      return null;
    }
  }

  String _resolvePlaylistUrl(String entry, String playlistUrl) {
    if (RegExp(r'^https?://', caseSensitive: false).hasMatch(entry)) return entry;
    final clean = playlistUrl.split('#').first.split('?').first;
    if (entry.startsWith('/')) {
      final origin =
          RegExp(r'^(https?://[^/]+)', caseSensitive: false).firstMatch(clean);
      return '${origin?[1] ?? ''}$entry';
    }
    return '${clean.substring(0, clean.lastIndexOf('/') + 1)}$entry';
  }

  Future<({int status, String body, List<String>? setCookies})> _fetch(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final res = await _dio.request<String>(
      url,
      data: body,
      options: Options(
        method: method,
        headers: headers,
        responseType: ResponseType.plain,
        followRedirects: true,
        validateStatus: (_) => true,
        receiveTimeout: const Duration(seconds: 20),
      ),
      cancelToken: null,
    );
    return (
      status: res.statusCode ?? 0,
      body: res.data ?? '',
      setCookies: res.headers.map['set-cookie'],
    );
  }
}

Map<String, dynamic>? _jsonMap(String body) {
  if (body.isEmpty) return null;
  try {
    final decoded = json.decode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}
