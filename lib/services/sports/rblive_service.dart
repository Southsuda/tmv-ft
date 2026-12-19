/// RB Live (rbtv77) sports provider.
///
/// Pipeline (all verified live, 2026-10-24):
///   1. `GET {host}/sfverx/api/match/live?language=1&sportType=<n>&stream=true`
///   2. `GET {host}/sfverx/api/match/detail?matchId=<id>&language=1&sportType=<n>&stream=true`
///   3. per feed: `GET {host}/api/stream/detail?matchId=…&sportType=…&streamId=…&siteType=…&digit=snd&withOriginal=true`
///      → `rb-session` header + ciphered URL
///   4. `decodeStreamUrl(cipher)` → the playable m3u8
///
/// Two things the source notes got wrong and this code assumes instead:
///   * `rb-session` is **not** universally required (the working CDN answered
///     200 with only the UA) — it is attached when available, never enforced.
///   * feeds are broken **per host**: one match answered 200 on
///     `10xstm2.top` and 403 on `3xstm2.one`, so every candidate is probed and
///     the playable ones are ordered first.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';
import 'rblive_crypto.dart';
import 'rblive_proxy.dart';
import 'rblive_proto.dart';

/// One HTTP response, independent of Dio so the service is unit-testable.
class RbHttpResponse {
  const RbHttpResponse({
    required this.status,
    required this.body,
    this.headers = const {},
  });

  final int status;
  final Uint8List body;
  final Map<String, String> headers;

  bool get ok => status >= 200 && status < 400;
}

typedef RbFetch = Future<RbHttpResponse> Function(
  String url, {
  Map<String, String>? headers,
});

/// Default transport. Kept thin: headers in, bytes out, no status validation so
/// the service can reason about 403/404 itself.
class DioRbFetcher {
  DioRbFetcher({Dio? dio, this.timeout = const Duration(seconds: 12)})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              responseType: ResponseType.bytes,
              validateStatus: (_) => true,
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 12),
            ),
          );

  final Dio _dio;
  final Duration timeout;

  Future<RbHttpResponse> call(
    String url, {
    Map<String, String>? headers,
  }) async {
    final res = await _dio.get<List<int>>(
      url,
      options: Options(
        headers: headers,
        responseType: ResponseType.bytes,
        validateStatus: (_) => true,
        receiveTimeout: timeout,
      ),
    );
    final data = res.data;
    return RbHttpResponse(
      status: res.statusCode ?? 0,
      body: data == null ? Uint8List(0) : Uint8List.fromList(data),
      headers: {
        for (final e in res.headers.map.entries)
          e.key: (e.value.isEmpty ? '' : e.value.first),
      },
    );
  }
}

class RbLiveService {
  RbLiveService({RbFetch? fetch, String? userAgent})
    : _fetch = fetch ?? DioRbFetcher().call,
      _liveProbe = fetch == null,
      userAgent = userAgent ?? buildRbUserAgent();

  final RbFetch _fetch;
  final String userAgent;

  /// True when this instance talks to the real network, i.e. when no test
  /// fetcher was injected. Only then is the signed `/super/` probe meaningful;
  /// unit tests keep the plain URL probe so their fixtures stay in charge.
  final bool _liveProbe;

  /// Ordered API hosts. The live host observed in the APK notes
  /// (`apis-live…`) answers a WAF stub (`oklm`) and must never be used.
  static const List<String> hosts = [
    'https://apis-data10.tcllu137fien.ru',
    'https://apis-data11.tcllu137fien.ru',
    'https://apis-data9.tcllu137fien.ru',
  ];

  /// sportType → the category key the Sports screen already has emoji/filters for.
  static const Map<int, String> sportKeys = {
    1: 'football',
    2: 'basketball',
    7: 'motorsport',
    14: 'fighting',
  };

  static const Set<int> defaultSportTypes = {1, 2, 7, 14};

  static const String origin = 'https://www.rbtv77.com';

  /// `language` on the API is a code, not a tag: **0 = English**, 1 = Simplified
  /// Chinese, 2 = Traditional Chinese (3 is rejected with HTTP 499). Verified
  /// live: `language=1` returns 美国职业大联盟联赛 / 奥兰多城, `language=0`
  /// returns "United States Major League Soccer" / "Orlando City".
  ///
  /// The fixture `title` field is English in every language, which is why the
  /// player's top bar said "Orlando City vs …" while the card's league and team
  /// names were Chinese.
  static const String rbLanguage = '0';

  String? _host;

  Map<String, String> get apiHeaders => {
    'User-Agent': userAgent,
    'Origin': origin,
    'Accept': 'application/x-protobuf,*/*',
  };

  /// Headers handed to the player. `rb-session` only when we have one.
  Map<String, String> playHeaders(String session) => {
    'User-Agent': userAgent,
    'Origin': origin,
    'Referer': '$origin/',
    'Accept': '*/*',
    if (session.isNotEmpty) 'rb-session': session,
  };

  // ── list ───────────────────────────────────────────────────────────────────

  /// Live + upcoming fixtures for [sportTypes], live and feedable first.
  Future<List<SportEventItem>> loadLiveMatches({
    Set<int> sportTypes = defaultSportTypes,
  }) async {
    final lists = await Future.wait(sportTypes.map(_matchesForType));
    final seen = <int>{};
    final matches = <RbMatch>[];
    for (final list in lists) {
      for (final m in list) {
        if (seen.add(m.id)) matches.add(m);
      }
    }

    matches.sort((a, b) {
      // Live matches with feeds first, then upcoming, then feed-less.
      final rankA = a.started ? (a.noFeeds ? 2 : 0) : 1;
      final rankB = b.started ? (b.noFeeds ? 2 : 0) : 1;
      if (rankA != rankB) return rankA.compareTo(rankB);
      return a.startMs.compareTo(b.startMs);
    });

    log(
      'sports: rbLive loaded ${matches.length} matches '
      '(${sportTypes.join(",")}) from ${_host ?? hosts.first}',
    );
    return matches.map(toEventItem).toList(growable: false);
  }

  SportEventItem toEventItem(RbMatch m) => SportEventItem(
    id: '${m.id}',
    title: m.title,
    category: sportKeys[m.sportType] ?? 'other',
    league: m.league,
    timestampSeconds: m.startMs ~/ 1000,
    homeTeam: m.homeName,
    awayTeam: m.awayName,
    homeTeamBadge: m.homeLogo.isEmpty ? null : m.homeLogo,
    awayTeamBadge: m.awayLogo.isEmpty ? null : m.awayLogo,
    isLive: m.started && !m.noFeeds,
    feedsPending: m.noFeeds,
    rawSourceKey: 'rb|${m.id}|${m.sportType}',
  );

  Future<List<RbMatch>> _matchesForType(int sportType) async {
    final res = await _get(
      '/sfverx/api/match/live?language=$rbLanguage&sportType=$sportType&stream=true',
    );
    if (res == null) return const [];
    final env = RbEnvelope.decode(res.body);
    if (!env.ok || env.data.isEmpty) {
      log(
        'sports: rbLive list sportType=$sportType code=${env.code} ${env.message}',
      );
      return const [];
    }
    final out = <RbMatch>[];
    try {
      for (final block in pbMessages(pbDecode(env.data), 1)) {
        final m = RbMatch.fromFields(block);
        if (m != null && m.sportType == 0) continue;
        if (m != null) out.add(m);
      }
    } on PbFormatException catch (e) {
      log('sports: rbLive list parse failed sportType=$sportType: $e');
    }
    return out;
  }

  // ── resolve ────────────────────────────────────────────────────────────────

  /// Resolve every feed of a match, probe it, and return playable ones first.
  ///
  /// Feeds that answer nothing are still returned (marked `playable: false` with
  /// a reason) so the sheet can say *why* a feed is missing instead of silently
  /// dropping a third of the list.
  Future<List<SportStreamSource>> resolveStreams({
    required int matchId,
    required int sportType,
    int maxFeeds = 12,
  }) async {
    final feeds = await _feedsFor(matchId: matchId, sportType: sportType);
    if (feeds.isEmpty) {
      log('sports: rbLive match $matchId has no feeds');
      return const [];
    }

    final capped = feeds.take(maxFeeds).toList(growable: false);
    final resolved = await _mapLimit<RbStream, _Candidate>(
      capped,
      6,
      (feed) => _resolveOne(matchId: matchId, sportType: sportType, feed: feed),
    );

    final candidates = resolved.whereType<_Candidate>().toList();
    if (candidates.isEmpty) return const [];

    await _mapLimit<_Candidate, void>(
      candidates,
      8,
      (c) async => c.probeResult = await _probe(c.url, c.session),
    );

    candidates.sort((a, b) {
      if (a.playable != b.playable) return a.playable ? -1 : 1;
      return a.index.compareTo(b.index);
    });

    final live = candidates.where((c) => c.playable).length;
    log(
      'sports: rbLive match $matchId resolved ${candidates.length} feeds, '
      '$live playable',
    );

    return candidates
        .map(
          (c) => SportStreamSource(
            name: c.name,
            url: c.url,
            language: languageFromName(c.name),
            headers: playHeaders(c.session),
            playable: c.playable,
            note: c.playable ? null : c.probeResult,
            matchId: matchId,
            sportType: sportType,
          ),
        )
        .toList(growable: false);
  }

  Future<List<RbStream>> _feedsFor({
    required int matchId,
    required int sportType,
  }) async {
    final res = await _get(
      '/sfverx/api/match/detail?matchId=$matchId&language=$rbLanguage'
      '&sportType=$sportType&stream=true',
    );
    if (res == null) return const [];
    final env = RbEnvelope.decode(res.body);
    if (!env.ok || env.data.isEmpty) {
      log('sports: rbLive detail $matchId code=${env.code} ${env.message}');
      return const [];
    }
    return RbStream.listFromData(env.data);
  }

  Future<_Candidate?> _resolveOne({
    required int matchId,
    required int sportType,
    required RbStream feed,
  }) async {
    final res = await _get(
      '/api/stream/detail?matchId=$matchId&sportType=$sportType'
      '&streamId=${feed.id}&siteType=${feed.siteType}&digit=snd&withOriginal=true',
    );
    if (res == null) return null;
    final detail = RbStreamDetail.decode(res.body, res.headers);
    final cipher = (detail.stream?.cipherUrl.isNotEmpty ?? false)
        ? detail.stream!.cipherUrl
        : feed.cipherUrl;
    final url = decodeStreamUrl(cipher);
    if (url.isEmpty) return null;
    return _Candidate(
      index: feed.id,
      name: feed.name.isEmpty ? 'Feed ${feed.id}' : feed.name,
      url: url,
      session: detail.session,
    );
  }

  /// Probe the playlist **and** the media behind it.
  ///
  /// Verified live: `play.10xstm2.top/hedy/…/index.m3u8` answers 200 while its
  /// segments answer `401 nginx Basic auth`. A playlist-only probe calls that
  /// feed playable and the player sits on a spinner forever, so a feed only
  /// counts as playable when a segment answers too.
  Future<String?> _probe(String url, String session, {int depth = 0}) async {
    // `/super/` feeds answer 403 to their own URL by design; the only honest
    // probe is the signed one the player will actually use.
    if (_liveProbe && url.contains('/super/') && session.isNotEmpty) {
      return await probeSuperFeed(url, session, userAgent: userAgent);
    }
    final headers = playHeaders(session);
    try {
      final res = await _fetch(
        url,
        headers: headers,
      ).timeout(const Duration(seconds: 6));
      if (!res.ok) return _reason(res.status);

      final body = utf8.decode(res.body, allowMalformed: true);
      if (!body.contains('#EXTM3U'))
        return null; // not HLS: nothing more to check

      // Master playlist → follow one variant before looking for a segment.
      final isMaster = body.contains('#EXT-X-STREAM-INF');
      final next = _firstUri(body, url);
      if (next == null) return null;
      if (isMaster && depth < 2) {
        return await _probe(next, session, depth: depth + 1);
      }

      final seg = await _fetch(
        next,
        headers: {...headers, 'Range': 'bytes=0-1'},
      ).timeout(const Duration(seconds: 6));
      if (seg.ok) return null;
      if (seg.status == 401) return 'media needs auth (401)';
      if (seg.status == 403) return 'host refused media (403)';
      return 'media http ${seg.status}';
    } on TimeoutException {
      return 'timed out';
    } catch (_) {
      return 'unreachable';
    }
  }

  String _reason(int status) => switch (status) {
    401 => 'media needs auth (401)',
    // A 403 here is the Tengine edge refusing the request: `X-Tengine-Error:
    // denied by Referer ACL` appears on every path of those hosts, `/`
    // included, and no header set the app itself uses opens it (§12.6). Not
    // a P2P case and not a header tweak.
    403 => 'host refuses this network (403)',
    404 => 'not found (404)',
    _ => 'http $status',
  };

  /// First non-comment URI in an m3u8, resolved against [base].
  static String? _firstUri(String playlist, String base) {
    for (final raw in const LineSplitter().convert(playlist)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) continue;
      if (line.startsWith('http')) return line;
      final slash = base.lastIndexOf('/');
      if (slash < 0) return null;
      return '${base.substring(0, slash)}/$line';
    }
    return null;
  }

  // ── transport ──────────────────────────────────────────────────────────────

  List<String> get _hostOrder =>
      _host == null ? hosts : [_host!, ...hosts.where((h) => h != _host)];

  Future<RbHttpResponse?> _get(String path) async {
    for (final host in _hostOrder) {
      try {
        final res = await _fetch('$host$path', headers: apiHeaders);
        if (res.ok) {
          if (_host != host) {
            _host = host;
            log('sports: rbLive using host $host');
          }
          return res;
        }
        log('sports: rbLive $host$path -> ${res.status}');
      } catch (e) {
        log('sports: rbLive $host$path failed: $e');
      }
    }
    return null;
  }
}

class _Candidate {
  _Candidate({
    required this.index,
    required this.name,
    required this.url,
    required this.session,
  });

  final int index;
  final String name;
  final String url;
  final String session;
  String? probeResult;

  bool get playable => probeResult == null;
}

/// `Future.wait` with a concurrency cap — the feed fan-out can be 11+ requests.
Future<List<R>> _mapLimit<T, R>(
  List<T> items,
  int limit,
  Future<R?> Function(T) task,
) async {
  if (items.isEmpty) return const [];
  final results = <R>[];
  var next = 0;

  Future<void> worker() async {
    while (true) {
      final i = next++;
      if (i >= items.length) return;
      final r = await task(items[i]);
      if (r != null) results.add(r);
    }
  }

  await Future.wait(
    List.generate(limit.clamp(1, items.length), (_) => worker()),
  );
  return results;
}

/// `rbapp/--dg-snd-app-30323/3.0.323/android_35_15/google_Pixel_8_arm64-v8a/Asia_Kuala_Lumpur/en`
String buildRbUserAgent({
  String deviceType = 'snd',
  String versionCode = '30323',
  String versionName = '3.0.323',
  String sdk = '35',
  String release = '15',
  String brand = 'google',
  String model = 'Pixel_8',
  String abi = 'arm64-v8a',
  String timezone = 'Asia_Kuala_Lumpur',
  String language = 'en',
}) =>
    'rbapp/--dg-$deviceType-app-$versionCode/$versionName/'
    'android_${sdk}_$release/${brand}_${model}_$abi/$timezone/$language';

/// Feed names carry a language tag: `1X EN`, `DZ IT`, `TD Arabic`, `TV VN`.
String? languageFromName(String name) {
  const tokens = {
    'EN': 'English',
    'US': 'English',
    'UK': 'English',
    'AR': 'Arabic',
    'ARABIC': 'Arabic',
    'IT': 'Italian',
    'FR': 'French',
    'PT': 'Portuguese',
    'ES': 'Spanish',
    'DE': 'German',
    'TH': 'Thai',
    'VN': 'Vietnamese',
    'ID': 'Indonesian',
    'MY': 'Malay',
    'TR': 'Turkish',
    'RU': 'Russian',
    'NL': 'Dutch',
    'JP': 'Japanese',
    'KR': 'Korean',
    'CN': 'Chinese',
  };
  final parts = name.toUpperCase().split(RegExp(r'[^A-Z]+'));
  for (final p in parts) {
    final hit = tokens[p];
    if (hit != null) return hit;
  }
  return null;
}
