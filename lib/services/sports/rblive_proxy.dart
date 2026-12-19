/// Makes RB Live `/super/` feeds playable for a normal player.
///
/// The signed playlist (§ docs/RBLIVE_SPORTS_PLAN.md 12.9) does not contain
/// segment URLs: every entry is a CSL name carrying `_ctump` / `_ctuph` /
/// `_ctutt`, and the media only answers when the request carries the server's
/// `rbHeaders` (Referer + Origin) — a player like mpv can do neither, because it
/// would have to decode the entry and add headers per segment.
///
/// This proxy closes that gap: it exposes
///
/// ```
/// http://127.0.0.1:<port>/live.m3u8   → the signed playlist, entries rewritten
/// http://127.0.0.1:<port>/live/<id>   → the decoded CSL segment, streamed
/// ```
///
/// The playlist is re-fetched on every `/live.m3u8` request (live playlists
/// rotate), so the id map is rebuilt each time; ids are monotonic, never reused,
/// and old ones are evicted so a long session cannot grow without bound.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'rblive_csl.dart';
import 'rblive_sign.dart';

/// Server-side playback config (`/api/common/params`).
///
/// `rbHeaders` is what the CDN front accepts as Referer/Origin; without it the
/// segment answers `403 Forbidden (NAR)`. It rotates, so it is fetched, not
/// hardcoded (the probes hardcode it only to keep them single-file).
///
/// The P2P fields mirror what RBTV+'s `ParamsManager` hands to
/// `HlsInjectManager.calcRBHeaders()` and `PPManager.globalInit()`:
/// `common:web:client` → `trd.iframePlayerDomains` (randomised into the
/// engine's Referer/Origin) and `common:p2p:v3` → the `swarmcloud-app`
/// provider (token, AppTracker announces, SG/HK signal lists for AS).
class RbLiveParams {
  const RbLiveParams({
    required this.rbHeaders,
    this.iframePlayerDomains = const [],
    this.p2pToken,
    this.p2pAnnounces = const [],
    this.p2pSignalMain = const [],
    this.p2pSignalBackup = const [],
  });

  final Map<String, String> rbHeaders;

  /// `common:web:client` → `trd.iframePlayerDomains`, live. Empty when the
  /// params document did not carry it; callers fall back to their defaults.
  final List<String> iframePlayerDomains;

  /// SwarmCloud token + tracker/signal endpoints (`common:p2p:v3`,
  /// provider `swarmcloud-app`). Null/empty when absent.
  final String? p2pToken;
  final List<String> p2pAnnounces;
  final List<String> p2pSignalMain;
  final List<String> p2pSignalBackup;

  /// Parse one decoded `common/params` document. Pure, so it is unit-tested
  /// against a fixture instead of the live network.
  factory RbLiveParams.fromParamsJson(Map<String, dynamic> all) {
    final headers = <String, String>{};
    List<String> iframeDomains = const [];
    String? token;
    List<String> announces = const [];
    List<String> signalMain = const [];
    List<String> signalBackup = const [];

    final v3 = all['common:p2p:v3'];
    if (v3 is String) {
      try {
        final cfg = jsonDecode(v3) as Map<String, dynamic>;
        final basic = cfg['basicConfig'];
        if (basic is Map && basic['rbHeaders'] is Map) {
          (basic['rbHeaders'] as Map).forEach((k, v) {
            if (v is String && v.isNotEmpty) headers['$k'] = v;
          });
        }
        final providers = cfg['providers'];
        if (providers is Map) {
          // `rules` puts `swarmcloud-app` first for app clients; fall back to
          // the first provider present, then to `swarmcloud-web`.
          final provider =
              (providers['swarmcloud-app'] ??
                      providers.values.firstWhere(
                        (v) => v is Map,
                        orElse: () => const {},
                      ))
                  as Map;
          final t = provider['token'];
          if (t is String && t.isNotEmpty) token = t;
          final ann = provider['announces'];
          if (ann is Map && ann['AppTracker'] is List) {
            announces = (ann['AppTracker'] as List)
                .whereType<String>()
                .where((s) => s.isNotEmpty)
                .toList();
          }
          final signals = provider['signals'];
          if (signals is Map) {
            // AS mapping, as PPManager resolves it for our region: main = SG
            // list, backup = HK list (signalsConfig takes both lists).
            List<String> listFor(String key) {
              final v = signals[key];
              return v is List
                  ? v.whereType<String>().where((s) => s.isNotEmpty).toList()
                  : const [];
            }

            signalMain = listFor('SG');
            signalBackup = listFor('HK');
            if (signalMain.isEmpty && signals.isNotEmpty) {
              final first = signals.values.first;
              if (first is List) {
                signalMain = first.whereType<String>().toList();
              }
            }
          }
        }
      } catch (_) {
        // A malformed p2p:v3 block must not lose the web:client parse below.
      }
    }

    final webClient = all['common:web:client'];
    if (webClient is String) {
      try {
        final wc = jsonDecode(webClient) as Map<String, dynamic>;
        final trd = wc['trd'];
        if (trd is Map && trd['iframePlayerDomains'] is List) {
          iframeDomains = (trd['iframePlayerDomains'] as List)
              .whereType<String>()
              .where((s) => s.isNotEmpty)
              .toList();
        }
      } catch (_) {
        // A malformed web:client block must not lose the P2P config above.
      }
    }

    return RbLiveParams(
      rbHeaders: headers,
      iframePlayerDomains: iframeDomains,
      p2pToken: token,
      p2pAnnounces: announces,
      p2pSignalMain: signalMain,
      p2pSignalBackup: signalBackup,
    );
  }

  static const List<String> paramsHosts = [
    'https://apis-data10.tcllu137fien.ru',
    'https://apis-data11.tcllu137fien.ru',
    'https://apis-data9.tcllu137fien.ru',
  ];

  static RbLiveParams? _cached;
  static DateTime? _cachedAt;

  static Future<RbLiveParams?> load({bool force = false}) async {
    final at = _cachedAt;
    if (!force &&
        _cached != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(minutes: 30)) {
      return _cached;
    }
    for (final host in paramsHosts) {
      try {
        final res =
            await Dio(
              BaseOptions(
                responseType: ResponseType.plain,
                validateStatus: (_) => true,
                connectTimeout: const Duration(seconds: 8),
                receiveTimeout: const Duration(seconds: 10),
              ),
            ).get<String>(
              '$host/api/common/params',
              options: Options(
                headers: {
                  'User-Agent': 'okhttp/4.9.0',
                  'Origin': 'https://www.rbtv77.com',
                },
              ),
            );
        final body = res.data ?? '';
        if (body.length < 1000) continue;
        // The whole params document is ROT47-encoded JSON.
        final decoded = _rot47(body);
        final all = jsonDecode(decoded) as Map<String, dynamic>;
        final parsed = RbLiveParams.fromParamsJson(all);
        if (parsed.rbHeaders.isEmpty) continue;
        _cached = parsed;
        _cachedAt = DateTime.now();
        log(
          'rbLive proxy: rbHeaders loaded (${parsed.rbHeaders['referer'] ?? parsed.rbHeaders}) '
          'iframe=${parsed.iframePlayerDomains.length} '
          'announces=${parsed.p2pAnnounces.length} '
          'signals=${parsed.p2pSignalMain.length}/${parsed.p2pSignalBackup.length}',
        );
        return _cached;
      } catch (e) {
        log('rbLive proxy: params from $host failed: $e');
      }
    }
    return _cached;
  }

  static String _rot47(String s) => String.fromCharCodes(
    s.codeUnits.map((c) => c >= 33 && c <= 126 ? 33 + ((c - 33 + 47) % 94) : c),
  );
}

/// A decoded segment the proxy knows how to fetch.
class _Segment {
  _Segment(this.url, this.headers);
  final String url;
  final Map<String, String> headers;
}

/// Local HLS proxy for one RB Live feed. One instance per playback.
class RbLiveProxy {
  RbLiveProxy({required this.session, this.userAgent = rbLiveUserAgent});

  final String session;
  final String userAgent;

  static const String rbLiveUserAgent =
      'Mozilla/5.0 (Linux; Android 14; CPH2747) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/128.0.0.0 Mobile Safari/537.36';

  /// App constant, identical in every captured `/super/` URL.
  static const String cdnBlob = '33624q9snUE0pQbiY3EmAmphZ3umqT0lYz9hMD%3D%3D';

  /// Path prefix inserted between the token and the feed path.
  static const String cdnPrefix = '/cfall/s2001/v3b/$cdnBlob';

  /// Fronts we know by name. The first healthy one is used; the app learns more
  /// from every segment's `_ctump`, so the list grows during a session.
  static const List<String> seedFronts = <String>[
    'fhlsport550.tbak163cluk.xyz',
    'yehudi.cfl202prol.xyz',
    'norris.cfl202prol.xyz',
  ];

  HttpServer? _server;
  Uri? _local;
  String _upstreamPath = ''; // e.g. /super/3x_892496.m3u8
  Map<String, String> _headers = const {};
  final Map<int, _Segment> _segments = <int, _Segment>{};
  final List<String> _fronts = <String>[...seedFronts];
  int _nextId = 1;
  String? _activeFront;
  bool _disposed = false;

  Uri? get localUri => _local;
  String? get activeFront => _activeFront;

  /// Start serving and return the local playlist URL.
  ///
  /// [feedUrl] is the raw feed address from the API (e.g.
  /// `http://ts77.3xstm2.one/super/3x_892496.m3u8`).
  Future<Uri?> open(String feedUrl, {Map<String, String>? extraHeaders}) async {
    final path = _feedPath(feedUrl);
    if (path == null) {
      log('rbLive proxy: not a /super/ feed: $feedUrl');
      return null;
    }
    _upstreamPath = path;
    final params = await RbLiveParams.load();
    _headers = <String, String>{
      'User-Agent': userAgent,
      // The signed path carries the token, but the front also wants the session
      // as a plain header (verified: without it every front answers 403).
      'rb-session': session,
      ...?extraHeaders,
      ...?params?.rbHeaders,
    };

    final first = await _fetchPlaylist();
    if (first == null) {
      log('rbLive proxy: no front answered the signed playlist');
      return null;
    }
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    _local = Uri.parse('http://127.0.0.1:${server.port}/live.m3u8');
    server.listen(
      _handle,
      onError: (Object e) => log('rbLive proxy: server error $e'),
    );
    log('rbLive proxy: ${_local!} -> $feedUrl (front $_activeFront)');
    return _local;
  }

  Future<void> stop() async {
    if (_disposed) return;
    _disposed = true;
    _segments.clear();
    await _server?.close(force: true);
    _server = null;
    _local = null;
  }

  // ── upstream ───────────────────────────────────────────────────────────────

  static String? _feedPath(String feedUrl) {
    final i = feedUrl.indexOf('/super/');
    if (i < 0) return null;
    return feedUrl.substring(i);
  }

  String _signedUrl(String front) =>
      'https://$front/token-${encodeStreamTokenA(session)}$cdnPrefix$_upstreamPath';

  Future<_Fetched?> _fetchPlaylist() async {
    for (final front in List<String>.of(_fronts)) {
      final url = _signedUrl(front);
      final res = await _get(url, headers: _headers);
      if (res == null) continue;
      if (res.status == 200 &&
          utf8.decode(res.bytes, allowMalformed: true).contains('#EXTM3U')) {
        _activeFront = front;
        return res;
      }
      log('rbLive proxy: front $front -> ${res.status}');
      // A dead front is dropped; a live-but-wrong one stays (it may host other
      // feeds) but does not block the next candidate.
    }
    return null;
  }

  Future<_Fetched?> _get(
    String url, {
    required Map<String, String> headers,
  }) async {
    // autoUncompress stays on: HttpClient always advertises gzip, and with it
    // off the playlist arrived compressed and never matched '#EXTM3U'.
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(url));
      headers.forEach((k, v) => req.headers.set(k, v));
      final res = await req.close().timeout(const Duration(seconds: 15));
      final bytes = await res
          .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c))
          .timeout(const Duration(seconds: 20));
      return _Fetched(
        res.statusCode,
        res.headers.contentType?.mimeType ?? '',
        bytes.takeBytes(),
        res.headers,
        url,
      );
    } catch (e) {
      log('rbLive proxy: GET $url failed: $e');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  // ── serving ────────────────────────────────────────────────────────────────

  Future<void> _handle(HttpRequest request) async {
    try {
      final path = request.uri.path;
      if (path == '/live.m3u8') {
        await _servePlaylist(request);
      } else if (path.startsWith('/live/')) {
        await _serveSegment(request, int.tryParse(path.substring(6)) ?? -1);
      } else {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
      }
    } catch (e) {
      log('rbLive proxy: handler error: $e');
      try {
        await request.response.close();
      } catch (_) {}
    }
  }

  Future<void> _servePlaylist(HttpRequest request) async {
    final fetched = await _fetchPlaylist();
    if (fetched == null) {
      request.response.statusCode = HttpStatus.badGateway;
      await request.response.close();
      return;
    }
    final body = utf8.decode(fetched.bytes, allowMalformed: true);
    final rewritten = rewriteLivePlaylist(body, (uri) {
      final target = cslTargetFrom(uri);
      final absolute =
          target?.url ??
          (Uri.tryParse(uri)?.hasScheme == true
              ? uri
              : Uri.parse(fetched.url).resolve(uri).toString());
      // Remember fronts disclosed by the segments themselves.
      if (target != null && !_fronts.contains(target.host))
        _fronts.add(target.host);
      final id = _nextId++;
      _segments[id] = _Segment(absolute, _headers);
      return '/live/$id';
    });
    _evictOldSegments();
    request.response.headers.contentType = ContentType(
      'application',
      'vnd.apple.mpegurl',
    );
    request.response.write(rewritten);
    await request.response.close();
  }

  Future<void> _serveSegment(HttpRequest request, int id) async {
    final seg = _segments[id];
    if (seg == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(seg.url));
      seg.headers.forEach((k, v) => req.headers.set(k, v));
      final range = request.headers.value(HttpHeaders.rangeHeader);
      if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
      final res = await req.close().timeout(const Duration(seconds: 20));
      request.response.statusCode = res.statusCode;
      final ct = res.headers.contentType;
      if (ct != null) request.response.headers.contentType = ct;
      // Content-Length is deliberately not forwarded: HttpClient may have
      // decompressed the body, so the upstream length would be a lie.
      await request.response.addStream(res);
      await request.response.close();
    } catch (e) {
      log('rbLive proxy: segment $id failed: $e');
      try {
        request.response.statusCode = HttpStatus.badGateway;
        await request.response.close();
      } catch (_) {}
    } finally {
      client.close(force: true);
    }
  }

  void _evictOldSegments() {
    const keep = 400;
    if (_segments.length <= keep) return;
    final drop = _segments.keys.toList()..sort();
    for (final id in drop.take(_segments.length - keep)) {
      _segments.remove(id);
    }
  }
}

/// Probe a `/super/` feed the way playback will use it.
///
/// Returns null when the feed is genuinely playable (signed playlist 200 **and**
/// one decoded segment 200), else a short reason for the sheet. The raw URL is
/// never the thing to probe: it answers 403 by design.
Future<String?> probeSuperFeed(
  String feedUrl,
  String session, {
  String userAgent = RbLiveProxy.rbLiveUserAgent,
}) async {
  final path = feedUrl.indexOf('/super/') < 0
      ? null
      : feedUrl.substring(feedUrl.indexOf('/super/'));
  if (path == null) return 'not a /super/ feed';
  final params = await RbLiveParams.load();
  final headers = <String, String>{
    'User-Agent': userAgent,
    'rb-session': session,
    ...?params?.rbHeaders,
  };
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
  try {
    _Fetched? playlist;
    String? front;
    for (final f in RbLiveProxy.seedFronts) {
      final res = await _probeGet(
        client,
        'https://$f/token-${encodeStreamTokenA(session)}'
        '${RbLiveProxy.cdnPrefix}$path',
        headers,
      );
      if (res != null &&
          res.status == 200 &&
          utf8.decode(res.bytes, allowMalformed: true).contains('#EXTM3U')) {
        playlist = res;
        front = f;
        break;
      }
    }
    if (playlist == null) return 'no front served the signed playlist';
    final body = utf8.decode(playlist.bytes, allowMalformed: true);
    final entry = const LineSplitter()
        .convert(body)
        .map((l) => l.trim())
        .firstWhere(
          (l) => l.isNotEmpty && !l.startsWith('#'),
          orElse: () => '',
        );
    if (entry.isEmpty) return 'playlist has no segment';
    final target = cslTargetFrom(entry);
    if (target == null) return 'segment is not CSL-encoded';
    final seg = await _probeGet(client, target.url, headers);
    if (seg == null) return 'segment fetch failed';
    if (seg.status != 200) return 'segment HTTP ${seg.status} (front $front)';
    return null;
  } finally {
    client.close(force: true);
  }
}

Future<_Fetched?> _probeGet(
  HttpClient client,
  String url,
  Map<String, String> headers,
) async {
  try {
    final req = await client.getUrl(Uri.parse(url));
    headers.forEach((k, v) => req.headers.set(k, v));
    final res = await req.close().timeout(const Duration(seconds: 15));
    final bytes = await res
        .fold<BytesBuilder>(BytesBuilder(copy: false), (b, c) => b..add(c))
        .timeout(const Duration(seconds: 20));
    return _Fetched(
      res.statusCode,
      res.headers.contentType?.mimeType ?? '',
      bytes.takeBytes(),
      res.headers,
      url,
    );
  } catch (e) {
    log('rbLive probe: $url failed: $e');
    return null;
  }
}

/// Rewrite a live playlist: keep every tag, replace every URI with [map]'s
/// answer. Pure, so it is unit-tested without a server.
String rewriteLivePlaylist(String body, String Function(String uri) map) {
  final out = StringBuffer();
  for (final raw in const LineSplitter().convert(body)) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-KEY') || line.startsWith('#EXT-X-MAP')) {
      // URI="…" inside a tag — network paths are not used by RB Live, but if one
      // appears it must be rewritten too or playback breaks.
      final replaced = line.replaceAllMapped(
        RegExp('URI="([^"]+)"'),
        (m) => 'URI="${map(m.group(1)!)}"',
      );
      out.writeln(replaced);
      continue;
    }
    if (line.startsWith('#')) {
      out.writeln(line);
      continue;
    }
    out.writeln(map(line));
  }
  return out.toString();
}

class _Fetched {
  const _Fetched(
    this.status,
    this.contentType,
    this.bytes,
    this.headers,
    this.url,
  );
  final int status;
  final String contentType;
  final Uint8List bytes;
  final HttpHeaders headers;

  /// The URL that produced this body, used to resolve relative playlist URIs.
  final String url;
}
