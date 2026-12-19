/// RB Live **web player** for the feeds our native path cannot play.
///
/// The `/hedy/` family (segments answer `401` Basic) is only playable through
/// the SwarmCloud swarm, and the native engine cannot join it: its tracker
/// announce carries the host app's package name + signing-cert SHA-1
/// (`com.p2pengine.core.tracking.j`), which the tracker binds to RBTV+'s
/// identity (verified 2026-11-05 — package-name and label tests both still
/// got 0 peers, while RBTV+ itself joins on the same device).
///
/// The **website** (`site04.superabbit77hd.skin`) runs the same backend: its
/// API (`apis-data10.tcpwe138stya.ru`, same protobuf paths) returns the
/// *identical* `/hedy/` URL, and its player joins the swarm over WebRTC with
/// **browser identity only** — no package, no certificate. Verified playing
/// live in Brave on-device (CEV beach volley, 2026-11-05).
///
/// So for P2P feeds we load the match's web player page in our WebView (the
/// streamed.pk embed pattern: embed UA + autoplay script + ad shield). The
/// player URL is built from the web API's match data:
///
/// ```text
/// {mirror}/id/{sport}/{leagueSlug}-{matchId}/{titleSlug}.html?icg=SUQ(ID)
/// e.g. https://site04.superabbit77hd.skin/id/volleyball/center-court-2265812/
///      live-vs-cev-beach-volley-european-cup-2026-final.html?icg=SUQ(ID)
/// ```
///
/// Mirrors rotate (`site04`/`site05`/`site06` were live 2026-11-05); the
/// resolve order tries them in turn and the player page itself is re-loaded
/// from the mirror that answered.
library;

import 'dart:async';

import '../../shared/logger.dart';
import 'rblive_crypto.dart';
import 'rblive_proto.dart';
import 'rblive_service.dart';

class RbWebPlayer {
  RbWebPlayer({RbFetch? fetch}) : _fetch = fetch ?? DioRbFetcher().call;

  final RbFetch _fetch;

  /// Web API host (`common` config `apis-data10` on the web domain).
  static const String webHost = 'https://apis-data10.tcpwe138stya.ru';

  /// Player-page mirrors, in the order they were live (2026-11-05).
  static const List<String> mirrors = [
    'https://site04.superabbit77hd.skin',
    'https://site05.superabbit77hd.skin',
    'https://site06.superabbit77hd.skin',
  ];

  /// Browser headers for the web API (the page's own Origin/Referer).
  static const Map<String, String> webHeaders = {
    'User-Agent':
        'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/137.0.0.0 Mobile Safari/537.36',
    'Origin': 'https://site04.superabbit77hd.skin',
    'Referer': 'https://site04.superabbit77hd.skin/',
    'Accept': 'application/x-protobuf,*/*',
  };

  /// sportType → the player-URL sport segment (observed: 13 → `volleyball`).
  static const Map<int, String> sportSlugs = {
    1: 'football',
    2: 'basketball',
    3: 'tennis',
    7: 'motorsport',
    13: 'volleyball',
    14: 'fighting',
  };

  static String sportSlug(int sportType) => sportSlugs[sportType] ?? 'others';

  /// `center court` → `center-court`; `live vs CEV Beach Volley…` likewise.
  static String slugify(String value) {
    return value
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
  }

  /// The match's player page on [base] (one of [mirrors]).
  static String playerUrl({
    required String base,
    required int matchId,
    required String league,
    required String title,
    required int sportType,
  }) {
    final b = base.endsWith('/') ? base.substring(0, base.length - 1) : base;
    return '$b/id/${sportSlug(sportType)}/${slugify(league)}-$matchId/'
        '${slugify(title)}.html?icg=SUQ(ID)';
  }

  /// Resolve the web player page that plays [feedUrl] (a decoded `/hedy/`
  /// address), or null when no live match carries it.
  ///
  /// Scans the web API's live lists (football first — most P2P volume),
  /// resolves each match's feeds through web `stream/detail`, and compares
  /// the decoded address. Results are cached per feed for the session.
  ///
  /// Scanning is parallel (3 matches at a time — more gets throttled by the
  /// web host and silently misses) with an overall deadline:
  /// the football list alone has 100+ matches, and a sequential scan
  /// starves the player long enough to fall back to the dead engine path.
  Future<String?> resolve(String feedUrl, {String? base}) async {
    final hit = _cache[feedUrl];
    if (hit != null) return hit;
    final deadline = DateTime.now().add(const Duration(seconds: 45));
    for (final sportType in const [1, 2, 13, 3, 7, 14]) {
      if (DateTime.now().isAfter(deadline)) {
        log('webplayer: resolve deadline hit before sport $sportType');
        break;
      }
      final matches = await _liveMatches(sportType);
      log('webplayer: sport $sportType matches=${matches.length}');
      final found = await _mapLimit<RbMatch, String>(
        matches,
        3,
        (m) => _playerUrlForMatch(m, feedUrl, base: base),
        deadline: deadline,
      );
      for (final url in found) {
        if (url != null) {
          _cache[feedUrl] = url;
          return url;
        }
      }
    }
    return null;
  }

  /// Resolve the player page for one known match directly (2 requests
  /// instead of a full list scan). Returns null when the match no longer
  /// carries [feedUrl] (ended/rotated) — the caller falls back to [resolve].
  Future<String?> resolveMatch({
    required int matchId,
    required int sportType,
    required String feedUrl,
    String? base,
  }) async {
    final cached = _cache[feedUrl];
    if (cached != null) return cached;
    final live = await _liveMatches(sportType);
    for (final m in live) {
      if (m.id != matchId) continue;
      final url = await _playerUrlForMatch(m, feedUrl, base: base);
      if (url != null) {
        _cache[feedUrl] = url;
        return url;
      }
      return null;
    }
    return null;
  }

  final Map<String, String> _cache = {};

  Future<List<RbMatch>> _liveMatches(int sportType) async {
    try {
      final res = await _fetch(
        '$webHost/sfverx/api/match/live?language=0&sportType=$sportType&stream=true',
        headers: webHeaders,
      ).timeout(const Duration(seconds: 10));
      if (!res.ok) return const [];
      final env = RbEnvelope.decode(res.body);
      if (!env.ok || env.data.isEmpty) return const [];
      final out = <RbMatch>[];
      for (final block in pbMessages(pbDecode(env.data), 1)) {
        final m = RbMatch.fromFields(block);
        if (m != null && m.sportType != 0) out.add(m);
      }
      return out;
    } catch (e) {
      log('webplayer: liveMatches failed: $e');
      return const [];
    }
  }

  Future<String?> _playerUrlForMatch(
    RbMatch match,
    String feedUrl, {
    String? base,
  }) async {
    try {
      final det = await _fetch(
        '$webHost/sfverx/api/match/detail?matchId=${match.id}'
        '&language=0&sportType=${match.sportType}&stream=true',
        headers: webHeaders,
      ).timeout(const Duration(seconds: 6));
      final feeds = RbStream.listFromData(RbEnvelope.decode(det.body).data);
      // A match-detail feed sometimes carries its ciphered URL directly —
      // compare without the extra `stream/detail` round trip when it does.
      for (final feed in feeds) {
        if (feed.cipherUrl.isNotEmpty &&
            decodeStreamUrl(feed.cipherUrl) == feedUrl) {
          return playerUrl(
            base: base ?? mirrors.first,
            matchId: match.id,
            league: match.league,
            title: match.title,
            sportType: match.sportType,
          );
        }
      }
      for (final feed in feeds) {
        final r = await _fetch(
          '$webHost/api/stream/detail?matchId=${match.id}'
          '&sportType=${match.sportType}&streamId=${feed.id}'
          '&siteType=${feed.siteType}&digit=snd&withOriginal=true',
          headers: webHeaders,
        ).timeout(const Duration(seconds: 6));
        final d = RbStreamDetail.decode(r.body, r.headers);
        if (d.stream == null) continue;
        if (decodeStreamUrl(d.stream!.cipherUrl) != feedUrl) continue;
        return playerUrl(
          base: base ?? mirrors.first,
          matchId: match.id,
          league: match.league,
          title: match.title,
          sportType: match.sportType,
        );
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}

/// `Future.wait` with a concurrency cap and an overall deadline — the
/// football list alone has 100+ matches to scan.
Future<List<R?>> _mapLimit<T, R>(
  List<T> items,
  int limit,
  Future<R?> Function(T) task, {
  DateTime? deadline,
}) async {
  if (items.isEmpty) return const [];
  final results = <R?>[];
  var next = 0;
  Future<void> worker() async {
    while (true) {
      if (deadline != null && DateTime.now().isAfter(deadline)) return;
      final i = next++;
      if (i >= items.length) return;
      results.add(await task(items[i]));
    }
  }

  await Future.wait(
    List.generate(limit.clamp(1, items.length), (_) => worker()),
  );
  return results;
}
