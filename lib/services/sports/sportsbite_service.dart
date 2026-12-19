/// SportsBite — open API + open HLS, no tokens, no cookies (SPORTSBITE_METHOD.md).
///
/// The whole chain is plain GETs:
///
/// ```text
/// GET /api/schedule?status=all&page=1&limit=100     → events + streams[].id
/// GET embed/schedule-embed/resolve?sid=s-…          → {status:"ready", inner}
/// GET embed<inner>                                  → shell HTML
///     var source = window.atob("<b64>")             → "/k/<opaque>" (stable)
/// GET embed/k/<opaque>                              → master → relative /v/<opaque>
/// GET embed/v/<opaque>                              → media playlist → open segments
/// ```
///
/// The feed handed to the player is the **master playlist URL**: ExoPlayer
/// walks master → variant → segments natively (its default UA passes the
/// embed host, and the segment CDN needs no headers at all). No relay, no
/// WebView, no `needsRbWebPlayer` — sportsbite URLs match none of those
/// predicates.
///
/// One hard requirement: the embed host answers **403 to anything that does
/// not look like a browser** (curl's default UA included), so every fetch this
/// service makes carries [browserUa].
library;

import 'dart:convert';

import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';
import 'rblive_service.dart' show DioRbFetcher, RbFetch;

class SportsBiteService {
  SportsBiteService({RbFetch? fetch}) : _fetch = fetch ?? DioRbFetcher().call;

  final RbFetch _fetch;

  static const String apiBase = 'https://sportsbite.org/api';
  static const String embedBase = 'https://embed.sportsbite.org';

  /// The embed host 403s non-browser UAs (`curl/…`, empty). ExoPlayer's own
  /// default (`ExoPlayerLib/2.x …`) and okhttp both pass unmodified, so the
  /// player needs no header injection — this one is only for our fetches.
  static const String browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36';

  /// How many of an event's servers are walked per resolve. Each costs three
  /// fetches (shell + master + variant), and the first servers are the ones
  /// SportsBite labels FHD.
  static const int maxServers = 3;

  /// Overall budget for one `resolveStreams` call: a cold channel can stay
  /// `channel warming` for minutes, so the walk stops starting new servers
  /// (and new retries) once it is spent.
  static const Duration resolveBudget = Duration(seconds: 30);

  /// Attempts per playlist while the channel's upstream reconnects
  /// (`503 {"error":"channel warming","retry_after":N}`). Their own player
  /// retries through the same state (restart → reload after 45 s).
  static const int warmAttempts = 3;

  /// Kickoff skew tolerated when matching an RB fixture onto a SportsBite
  /// event — providers round kickoffs differently, and live games started
  /// within the last hours.
  static const Duration matchWindow = Duration(hours: 6);

  Map<String, String> get _h => {'user-agent': browserUa};

  // ─────────────────────────────────────────────────────────────────────── list

  /// Today's schedule (live + upcoming; the API has no `finished` status),
  /// mapped into the app's event model. `rawSourceKey` is `sb|s-id,s-id,…`.
  Future<List<SportEventItem>> loadEvents({
    String status = 'all',
    int limit = 100,
  }) async {
    final url = '$apiBase/schedule?status=$status&page=1&limit=$limit';
    try {
      final res = await _fetch(url, headers: _h).timeout(
        const Duration(seconds: 15),
      );
      if (!res.ok) {
        log('sports: sb schedule -> ${res.status}');
        return const [];
      }
      final decoded = jsonDecode(utf8.decode(res.body, allowMalformed: true));
      if (decoded is! Map<String, dynamic>) return const [];
      final events = decoded['events'];
      if (events is! List) return const [];
      final out = <SportEventItem>[];
      for (final raw in events) {
        final e = eventFromSchedule(raw);
        if (e != null) out.add(e);
      }
      return out;
    } catch (e) {
      log('sports: sb schedule failed: $e');
      return const [];
    }
  }

  /// One `/api/schedule` event → [SportEventItem]. `null` when unusable.
  /// Static and pure so the mapping is unit-testable without the network.
  static SportEventItem? eventFromSchedule(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final id = _s(raw['id']);
    if (id == null || id.isEmpty) return null;

    // `teams.home` is usually {name, logo} and may be an empty string for
    // fights, where the title ("UFC 335: Oliveira vs Lopes") carries the bout.
    String team(Object? v) {
      if (v is String) return v;
      if (v is Map) return _s(v['name']) ?? '';
      return '';
    }

    final teams = raw['teams'];
    final home = teams is Map ? team(teams['home']) : '';
    final away = teams is Map ? team(teams['away']) : '';
    final title = _s(raw['title']) ?? (home.isEmpty ? id : '$home vs $away');

    // `timestamp` is epoch **milliseconds** (starts_at agrees); the model
    // works in seconds.
    final tsMs = (raw['timestamp'] as num?)?.toInt();
    final ts = tsMs != null ? tsMs ~/ 1000 : 0;

    final streams = raw['streams'];
    final sids = <String>[];
    if (streams is List) {
      for (final s in streams) {
        if (s is Map) {
          final sid = _s(s['id']);
          if (sid != null && sid.isNotEmpty) sids.add(sid);
        }
      }
    }

    final tournament = raw['tournament'];
    final status = _s(raw['status']);
    final isLive = status == 'live';

    String? badge(Object? v) {
      if (v is Map) return _s(v['logo']);
      return null;
    }

    return SportEventItem(
      id: id,
      title: title,
      category: _s(raw['sport']) ?? '',
      timestampSeconds: ts,
      homeTeam: home,
      awayTeam: away,
      homeTeamBadge: teams is Map ? badge(teams['home']) : null,
      awayTeamBadge: teams is Map ? badge(teams['away']) : null,
      isLive: isLive,
      // No feeds yet while kickoff is ahead — the sheet shows the pending
      // state instead of an empty resolver spinner.
      feedsPending: !isLive,
      league: tournament is Map ? (_s(tournament['name']) ?? '') : '',
      rawSourceKey: sids.isEmpty ? null : 'sb|${sids.join(',')}',
    );
  }

  // ─────────────────────────────────────────────────────────────────── resolve

  /// Resolve an event's streams. `rawSourceKey` is `sb|s-id,s-id,…`.
  ///
  /// Feeds whose resolver says `ready` are always returned (the sheet can
  /// explain a dead one via `playable: false` + `note`); feeds the resolver
  /// calls `not_started`/`gone` do not exist yet and are skipped.
  Future<List<SportStreamSource>> resolveStreams(String rawSourceKey) async {
    final key = rawSourceKey.startsWith('sb|')
        ? rawSourceKey.substring(3)
        : rawSourceKey;
    final sids = key
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        // The forestgump view prefixes ids with `fg-sh-`; the resolver only
        // knows the plain `s-…` form the schedule hands out.
        .map((s) => s.startsWith('fg-sh-') ? s.substring(6) : s);

    final deadline = DateTime.now().add(resolveBudget);
    final out = <SportStreamSource>[];
    for (final sid in sids) {
      if (out.length >= maxServers) break;
      if (DateTime.now().isAfter(deadline)) {
        log('sports: sb resolve budget spent after ${out.length} servers');
        break;
      }
      final feed = await _resolveOne(sid, out.length + 1, deadline);
      if (feed != null) out.add(feed);
    }
    if (out.isEmpty) log('sports: sb $rawSourceKey produced no feeds');
    return out;
  }

  /// resolver → shell → `/k/` master → `/v/` variant, in that order. Any
  /// failure after `status: ready` yields the feed marked unplayable (so the
  /// sheet shows *why*), never a silent drop.
  Future<SportStreamSource?> _resolveOne(
    String sid,
    int index,
    DateTime deadline,
  ) async {
    SportStreamSource dead(String note) => SportStreamSource(
      name: 'SportsBite $index',
      url: '',
      playable: false,
      note: note,
    );

    try {
      // 1. Availability. `status` is the machine-readable answer the site's
      //    own player polls every 5 s: ready | not_started | no_server | gone.
      final rj = await _json(
        '$embedBase/schedule-embed/resolve?sid=${Uri.encodeComponent(sid)}',
      );
      if (rj == null) return dead('resolve failed');
      final status = _s(rj['status']);
      if (status != 'ready') {
        log('sports: sb $sid resolver=$status');
        return null; // not started yet / withdrawn — no feed exists
      }
      final inner = _s(rj['inner']);
      if (inner == null || inner.isEmpty) return dead('resolve gave no path');

      // 2. Player shell → base64'd playlist path (stable per sid).
      final shell = await _get('$embedBase$inner');
      if (shell == null) return dead('player shell unreachable');
      final kPath = extractShellSource(shell);
      if (kPath == null) return dead('shell source not found');
      final masterUrl = '$embedBase$kPath';

      // 3. Master playlist: proof of life + the variant to probe.
      final mr = await _getWarm(masterUrl, deadline);
      final masterBody = mr.body;
      if (masterBody == null || !masterBody.contains('#EXTM3U')) {
        return dead(mr.warming ? 'channel warming' : 'master playlist not answering');
      }
      final variant = pickVariant(masterBody);
      if (variant == null) return dead('master lists no variant');

      // 4. Variant playlist: the media playlist the player will load too.
      //    Absolute, root-relative and master-relative forms all occur.
      final mediaUrl = variant.startsWith('http')
          ? variant
          : variant.startsWith('/')
              ? '$embedBase$variant'
              : _resolveRelative(masterUrl, variant);
      final vr = await _getWarm(mediaUrl, deadline);
      final mediaBody = vr.body;
      if (mediaBody == null || !mediaBody.contains('#EXTM3U')) {
        return dead(vr.warming ? 'channel warming' : 'media playlist not answering');
      }

      return SportStreamSource(
        name: 'SportsBite $index',
        url: masterUrl,
        quality: variantQuality(masterBody),
        language: 'English',
      );
    } catch (e) {
      log('sports: sb $sid resolve failed: $e');
      return dead('resolve failed ($e)');
    }
  }

  // ────────────────────────────────────────────────────────── pure pipeline bits

  /// The shell's `var source = window.atob("<b64>")` → the `/k/…` path it
  /// decodes to. `null` when the marker is missing (page changed / not a
  /// shell).
  static String? extractShellSource(String html) {
    final m = RegExp(
      r'''window\.atob\(\s*["']([A-Za-z0-9+/=_-]+)["']\s*\)''',
    ).firstMatch(html);
    if (m == null) return null;
    var b64 = m.group(1)!.replaceAll('-', '+').replaceAll('_', '/');
    while (b64.length % 4 != 0) {
      b64 += '=';
    }
    try {
      final path = utf8.decode(base64.decode(b64), allowMalformed: true).trim();
      return path.startsWith('/k/') ? path : null;
    } catch (_) {
      return null;
    }
  }

  /// First URI line of a master playlist — the (single) variant. Relative
  /// paths and absolute URLs both accepted.
  static String? pickVariant(String master) {
    for (final line in const LineSplitter().convert(master)) {
      final t = line.trim();
      if (t.isEmpty || t.startsWith('#')) continue;
      return t;
    }
    return null;
  }

  /// `#EXT-X-STREAM-INF:…RESOLUTION=1920x1080` → `1080p` (null when the
  /// master does not advertise a resolution).
  static String? variantQuality(String master) {
    final m = RegExp(
      r'RESOLUTION=\d+x(\d+)',
      caseSensitive: false,
    ).firstMatch(master);
    return m == null ? null : '${m.group(1)}p';
  }

  /// Join a relative variant path onto the master's URL the way a player
  /// would (`…/k/a/b` + `../v/c` → `…/v/c`).
  static String _resolveRelative(String base, String rel) {
    final uri = Uri.parse(base);
    final segs = uri.pathSegments.toList();
    if (segs.isNotEmpty) segs.removeLast();
    for (final part in rel.split('/')) {
      if (part == '.' || part.isEmpty) continue;
      if (part == '..') {
        if (segs.isNotEmpty) segs.removeLast();
      } else {
        segs.add(part);
      }
    }
    return uri.replace(pathSegments: segs).toString();
  }

  // ───────────────────────────────────────────────────────────── cross-source

  /// The SportsBite event that corresponds to [target] (an RB fixture):
  /// normalized team names in either order inside [matchWindow]. Fights have
  /// no team names on either side, so their titles must contain each other.
  /// Static and pure — the matching rules are unit-testable.
  static SportEventItem? matchFor(
    SportEventItem target,
    List<SportEventItem> candidates,
  ) {
    final tHome = _norm(target.homeTeam);
    final tAway = _norm(target.awayTeam);
    final tTitle = _norm(target.title);
    final hasTeams = tHome.isNotEmpty && tAway.isNotEmpty;

    for (final c in candidates) {
      if (c.rawSourceKey == null) continue;
      final cHome = _norm(c.homeTeam);
      final cAway = _norm(c.awayTeam);

      bool ok;
      if (hasTeams && cHome.isNotEmpty && cAway.isNotEmpty) {
        ok = _pairMatches(tHome, tAway, cHome, cAway) ||
            _pairMatches(tHome, tAway, cAway, cHome);
      } else {
        // No team names (fights, or a provider that only sends a title):
        // the titles must at least refer to the same bout.
        final cTitle = _norm(c.title);
        ok = tTitle.length >= 10 &&
            cTitle.length >= 10 &&
            (tTitle.contains(cTitle) || cTitle.contains(tTitle));
      }
      if (!ok) continue;

      if (target.timestampSeconds > 0 && c.timestampSeconds > 0) {
        final dt = (target.timestampSeconds - c.timestampSeconds).abs();
        if (dt > matchWindow.inSeconds) continue;
      } else if (!c.isLive) {
        // No timestamps to compare: only a live candidate is safe to bet on.
        continue;
      }
      return c;
    }
    return null;
  }

  static bool _pairMatches(String a1, String a2, String b1, String b2) =>
      _nameMatches(a1, b1) && _nameMatches(a2, b2);

  /// Equal, or one contains the other — "Man Utd" ⊂ "Manchester United"
  /// needs a length floor so short names cannot match by accident.
  static bool _nameMatches(String a, String b) {
    if (a == b) return true;
    if (a.length < 5 || b.length < 5) return false;
    return a.contains(b) || b.contains(a);
  }

  /// Lowercase, alphanumerics only: "Utah Mammoth" / "utahmammoth".
  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

  // ───────────────────────────────────────────────────────────────── transport

  Future<Map<String, dynamic>?> _json(String url) async {
    final body = await _get(url);
    if (body == null) return null;
    final decoded = jsonDecode(body);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  /// GET with the browser UA; `null` on a non-2xx or a transport error.
  Future<String?> _get(String url) async {
    try {
      final res = await _fetch(url, headers: _h).timeout(
        const Duration(seconds: 15),
      );
      if (!res.ok) {
        log('sports: sb GET $url -> ${res.status}');
        return null;
      }
      return utf8.decode(res.body, allowMalformed: true);
    } catch (e) {
      log('sports: sb GET $url failed: $e');
      return null;
    }
  }

  /// GET that rides out the channel warm-up: `503 {"error":"channel warming",
  /// "retry_after":N}` means the channel's upstream is reconnecting — their
  /// own player retries through it, and so do we, bounded by [warmAttempts]
  /// and the caller's [deadline].
  ///
  /// `warming` reports that the last answer *was* the warm-up state, which
  /// lets the caller distinguish "channel coming up" from "playlist broken".
  Future<({String? body, bool warming})> _getWarm(
    String url,
    DateTime deadline,
  ) async {
    var warming = false;
    for (var attempt = 1; attempt <= warmAttempts; attempt++) {
      try {
        final res = await _fetch(url, headers: _h).timeout(
          const Duration(seconds: 15),
        );
        if (res.ok) {
          return (
            body: utf8.decode(res.body, allowMalformed: true),
            warming: false,
          );
        }
        if (res.status == 503) {
          final text = utf8.decode(res.body, allowMalformed: true);
          warming = text.contains('warming');
          if (warming && attempt < warmAttempts && DateTime.now().isBefore(deadline)) {
            final wait = _retryAfter(text);
            log(
              'sports: sb warming ($attempt/$warmAttempts, '
              'waiting ${wait.inSeconds}s) $url',
            );
            await Future.delayed(wait);
            continue;
          }
        }
        log('sports: sb GET $url -> ${res.status}');
        return (body: null, warming: warming);
      } catch (e) {
        log('sports: sb GET $url failed: $e');
        return (body: null, warming: warming);
      }
    }
    return (body: null, warming: warming);
  }

  /// `retry_after` from a warming body (seconds, default 2, capped at 5 so a
  /// bad hint cannot stall the whole resolve).
  static Duration _retryAfter(String body) {
    final m = RegExp(r'"retry_after"\s*:\s*(\d+)').firstMatch(body);
    final raw = int.tryParse(m?.group(1) ?? '') ?? 2;
    return Duration(seconds: raw < 0 ? 0 : (raw > 5 ? 5 : raw));
  }

  static String? _s(Object? v) => v is String ? v : null;
}
