/// LiveTV.sx sports provider — see `method.md` at workspace root.
///
/// Catalog is the broadcasts page (HTML); RSS is only a bonus when the CDN
/// allows it. Feeds are one AJAX hop + one embed hop to open HLS.
library;

import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../../models/sports/sports_models.dart';
import '../../shared/logger.dart';

/// One browser channel row from LiveTV's `show_webplayer(...)` HTML.
class LivetvChannel {
  const LivetvChannel({
    required this.type,
    required this.code,
    required this.eid,
    required this.lid,
    required this.ci,
    required this.si,
  });

  final String type;
  final String code;
  final String eid;
  final String lid;
  final String ci;
  final String si;
}

class LivetvService {
  LivetvService({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 12),
              receiveTimeout: const Duration(seconds: 20),
              validateStatus: (_) => true,
              responseType: ResponseType.bytes,
              headers: const {
                'User-Agent':
                    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
                    '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36',
              },
            ),
          );

  final Dio _dio;

  static const String rssUrl =
      'https://cdn.livetv-924.me/rss/upcoming_en.xml';
  static const String renewLinksUrl =
      'https://livetv.sx/ajax/renewlinks.php';
  static const String upcomingUrl = 'https://livetv.sx/enx/allupcoming/';
  static const String webPlayer2Url = 'https://livetv.sx/webplayer2.php';

  static const String _browserUa =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

  /// Types whose embed page is known to expose an open m3u8 (method.md ④).
  static const _hlsTypes = {'tvope', 'alieztv', 'aliez', 'aliezsd'};

  // ── Catalog ───────────────────────────────────────────────────────────────

  Future<List<SportEventItem>> loadEvents() async {
    // Primary: the broadcasts page. RSS on the CDN started answering 403,
    // so HTML is the source that always works on-device.
    final html = await _fetchUpcomingHtml();
    var items = <SportEventItem>[];
    if (html != null && html.isNotEmpty) {
      items = parseUpcomingHtml(html);
      log('livetv: catalog from allupcoming=${items.length}');
    }

    // Bonus: RSS when it still answers (full week + kickoffs).
    final rssItems = await _fetchRssItems();
    if (rssItems.isNotEmpty) {
      final seen = {for (final e in items) e.id};
      final merged = [...items];
      for (final e in rssItems) {
        if (seen.add(e.id)) merged.add(e);
      }
      // Prefer RSS timestamps/league when HTML only had a clock time.
      final byId = {for (final e in rssItems) e.id: e};
      items = [
        for (final e in merged)
          if (byId.containsKey(e.id) && e.timestampSeconds <= 0)
            _withMeta(e, byId[e.id]!)
          else
            e,
      ];
      log('livetv: RSS merged, total=${items.length}');
    }

    // Live badges: allupcoming live.gif is authoritative for HTML rows;
    // re-fetch is unnecessary if we already used that page (parseUpcomingHtml).
    if (items.isEmpty) {
      log('livetv: catalog empty (html=${html != null}, rss=${rssItems.length})');
    }
    return items;
  }

  SportEventItem _withMeta(SportEventItem html, SportEventItem rss) {
    return SportEventItem(
      id: html.id,
      title: html.title.isNotEmpty ? html.title : rss.title,
      category: html.category.isNotEmpty ? html.category : rss.category,
      timestampSeconds: rss.timestampSeconds > 0
          ? rss.timestampSeconds
          : html.timestampSeconds,
      homeTeam: html.homeTeam.isNotEmpty ? html.homeTeam : rss.homeTeam,
      awayTeam: html.awayTeam.isNotEmpty ? html.awayTeam : rss.awayTeam,
      homeTeamBadge: html.homeTeamBadge ?? rss.homeTeamBadge,
      awayTeamBadge: html.awayTeamBadge ?? rss.awayTeamBadge,
      poster: html.poster ?? rss.poster,
      isLive: html.isLive || rss.isLive,
      streams: html.streams,
      rawSourceKey: html.rawSourceKey ?? rss.rawSourceKey,
      league: html.league.isNotEmpty ? html.league : rss.league,
      feedsPending: html.feedsPending,
    );
  }

  Future<String?> _fetchUpcomingHtml() async {
    try {
      final res = await _dio.get<List<int>>(
        upcomingUrl,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'User-Agent': _browserUa,
            'Accept': 'text/html,application/xhtml+xml,*/*',
            'Referer': 'https://livetv.sx/enx/',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) {
        log('livetv: allupcoming HTTP ${res.statusCode}');
        return null;
      }
      return utf8.decode(res.data!, allowMalformed: true);
    } catch (e) {
      log('livetv: allupcoming fetch failed: $e');
      return null;
    }
  }

  Future<List<SportEventItem>> _fetchRssItems() async {
    try {
      final res = await _dio.get<List<int>>(
        rssUrl,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'User-Agent': _browserUa,
            'Accept': 'application/xml,*/*',
            'Referer': 'https://livetv.sx/enx/',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) {
        log('livetv: RSS HTTP ${res.statusCode}');
        return const [];
      }
      final xml = utf8.decode(res.data!, allowMalformed: true);
      final items = _parseRss(xml);
      log('livetv: RSS items=${items.length}');
      return items;
    } catch (e) {
      log('livetv: RSS failed: $e');
      return const [];
    }
  }

  /// Parse `/enx/allupcoming/` rows into events (also sets live from gif).
  @visibleForTesting
  List<SportEventItem> parseUpcomingHtml(String html) {
    final liveIds = parseLiveIds(html);
    final byId = <String, SportEventItem>{};

    // <a … href="/enx/eventinfo/<id>_<slug>/">Title</a> … evdesc …
    final rowRe = RegExp(
      r'href="[^"]*eventinfo/(\d+)_([^"]*)"[^>]*>([\s\S]*?)</a>'
      r'(?:(?!eventinfo/)[\s\S]){0,500}?'
      r'evdesc">(.*?)</span>',
      multiLine: true,
    );

    for (final m in rowRe.allMatches(html)) {
      final id = m.group(1)!;
      final rawTitle = _decodeXml(_stripTags(m.group(3) ?? '')).trim();
      final meta = _decodeXml(_stripTags(m.group(4) ?? ''))
          .replaceAll('<br>', ' ')
          .replaceAll('\n', ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (rawTitle.isEmpty) continue;

      final (home, away) = _splitTeams(rawTitle);
      final ts = _parseEvdescTime(meta);
      final league = _parseEvdescLeague(meta);
      final cat = _guessCategory(html, m.start);

      byId[id] = SportEventItem(
        id: id,
        title: rawTitle,
        category: cat,
        timestampSeconds: ts,
        homeTeam: home,
        awayTeam: away,
        isLive: liveIds.contains(id),
        rawSourceKey: 'livetv|$id',
        league: league,
      );
    }

    // Live ids without a matched row still matter if RSS adds them later.
    final items = byId.values.toList();
    log(
      'livetv: parsed ${items.length} rows, '
      '${items.where((e) => e.isLive).length} live',
    );
    return items;
  }

  String _stripTags(String s) =>
      s.replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
          .replaceAll(RegExp(r'<[^>]+>'), '');

  /// `29 November at 12:30` or `12:30 (League)` → epoch seconds (0 if unknown).
  int _parseEvdescTime(String meta) {
    // Full date form from allupcoming: "29 November at 12:30 (Italy. Serie A)"
    final full = RegExp(
      r'(\d{1,2})\s+([A-Za-z]+)\s+at\s+(\d{1,2}):(\d{2})',
    ).firstMatch(meta);
    if (full != null) {
      final months = _monthMap();
      final mon = months[full.group(2)!.toLowerCase()];
      if (mon != null) {
        final d = DateTime(
          DateTime.now().year,
          mon,
          int.parse(full.group(1)!),
          int.parse(full.group(3)!),
          int.parse(full.group(4)!),
        );
        // If that date is in the past, assume next year (season roll).
        final now = DateTime.now();
        final adj = d.isBefore(now.subtract(const Duration(days: 1)))
            ? d.add(const Duration(days: 366))
            : d;
        return adj.millisecondsSinceEpoch ~/ 1000;
      }
    }
    // Short form: "17:30 (NBA)" — today in local time.
    final short = RegExp(r'\b(\d{1,2}):(\d{2})\b').firstMatch(meta);
    if (short != null) {
      final now = DateTime.now();
      final d = DateTime(
        now.year,
        now.month,
        now.day,
        int.parse(short.group(1)!),
        int.parse(short.group(2)!),
      );
      return d.millisecondsSinceEpoch ~/ 1000;
    }
    return 0;
  }

  String _parseEvdescLeague(String meta) {
    final m = RegExp(r'\(([^)]+)\)').firstMatch(meta);
    return m?.group(1)?.trim() ?? '';
  }

  /// Nearest sport section header before this row (`Football`, `Basketball`…).
  String _guessCategory(String html, int at) {
    const sports = [
      'football',
      'soccer',
      'ice hockey',
      'hockey',
      'basketball',
      'tennis',
      'volleyball',
      'baseball',
      'handball',
      'rugby',
      'cricket',
      'boxing',
      'mma',
      'futsal',
      'table tennis',
      'darts',
      'golf',
      'motorsport',
      'formula',
      'esports',
      'other sports',
    ];
    final window = html.substring(0, at).toLowerCase();
    int? bestPos;
    String? best;
    for (final s in sports) {
      final m = RegExp('<b>\\s*${RegExp.escape(s)}\\s*</b>').allMatches(window);
      if (m.isEmpty) continue;
      final pos = m.last.end;
      if (bestPos == null || pos > bestPos) {
        bestPos = pos;
        best = s;
      }
    }
    return best ?? 'other';
  }

  Map<String, int> _monthMap() => const {
    'january': 1,
    'february': 2,
    'march': 3,
    'april': 4,
    'may': 5,
    'june': 6,
    'july': 7,
    'august': 8,
    'september': 9,
    'october': 10,
    'november': 11,
    'december': 12,
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };

  @visibleForTesting
  Set<String> parseLiveIds(String html) {
    // link → live.gif soon after, without crossing the next event link.
    final re = RegExp(
      r'eventinfo/(\d+)(?:(?!eventinfo/)[\s\S]){0,250}?live\.gif',
    );
    final out = <String>{};
    for (final m in re.allMatches(html)) {
      out.add(m.group(1)!);
    }
    return out;
  }

  @visibleForTesting
  List<SportEventItem> parseRss(String xml) => _parseRss(xml);

  List<SportEventItem> _parseRss(String xml) {
    final out = <SportEventItem>[];
    final itemRe = RegExp(r'<item>([\s\S]*?)</item>', multiLine: true);
    final titleRe = RegExp(r'<title>([\s\S]*?)</title>', multiLine: true);
    final linkRe = RegExp(r'<link>([\s\S]*?)</link>', multiLine: true);
    final descRe = RegExp(
      r'<description>([\s\S]*?)</description>',
      multiLine: true,
    );
    final dateRe = RegExp(r'<pubDate>([\s\S]*?)</pubDate>', multiLine: true);

    for (final m in itemRe.allMatches(xml)) {
      final body = m.group(1) ?? '';
      final title = _decodeXml(_first(titleRe, body) ?? '');
      final link = _decodeXml(_first(linkRe, body) ?? '');
      final desc = _decodeXml(_first(descRe, body) ?? '');
      final pub = _first(dateRe, body) ?? '';
      if (title.isEmpty || link.isEmpty) continue;

      final eid = _eventIdFromLink(link);
      if (eid == null || eid.isEmpty) continue;

      final ts = _parseRfc1123(pub);
      final cat = _categoryFromDescription(desc);
      final league = _leagueFromDescription(desc);

      final parts = _splitTeams(title);
      // pubDate is kickoff. Broad window: RSS alone can lag; allupcoming
      // live.gif pass in loadEvents is authoritative when available.
      var live = false;
      if (ts > 0) {
        final start = DateTime.fromMillisecondsSinceEpoch(ts * 1000);
        final now = DateTime.now();
        live = !now.isBefore(start) &&
            now.difference(start) < const Duration(hours: 8);
      }

      out.add(
        SportEventItem(
          id: eid,
          title: title,
          category: cat,
          timestampSeconds: ts,
          homeTeam: parts.$1,
          awayTeam: parts.$2,
          isLive: live,
          rawSourceKey: 'livetv|$eid',
          league: league,
        ),
      );
    }
    return out;
  }

  String? _eventIdFromLink(String link) {
    // …/eventinfo/676111033_slug/ or …/eventinfo/676111033__/
    final m = RegExp(r'eventinfo/(\d+)').firstMatch(link);
    return m?.group(1);
  }

  (String, String) _splitTeams(String title) {
    final t = title.trim();
    for (final sep in [' – ', ' - ', ' — ']) {
      final i = t.indexOf(sep);
      if (i > 0) {
        final home = t.substring(0, i).trim();
        final away = t.substring(i + sep.length).trim();
        if (home.isNotEmpty && away.isNotEmpty) return (home, away);
      }
    }
    return ('', '');
  }

  String _categoryFromDescription(String desc) {
    final first = desc.split('.').first.trim().toLowerCase();
    if (first.isEmpty) return 'other';
    // “American Football” style two-word sports stay joined; single token used as key.
    return first;
  }

  String _leagueFromDescription(String desc) {
    final parts = desc.split('.');
    if (parts.length < 2) return '';
    return parts.sublist(1).join('.').trim();
  }

  int _parseRfc1123(String pub) {
    // "Sun, 29 Nov 2026 12:30:00 +0000" / "GMT"
    final s = pub.trim();
    final re = RegExp(
      r'^[A-Za-z]{3},\s+(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
      r'(\d{2}):(\d{2}):(\d{2})\s+([+-]\d{4}|GMT|UTC)$',
    );
    final m = re.firstMatch(s);
    if (m == null) {
      try {
        return DateTime.parse(s).toUtc().millisecondsSinceEpoch ~/ 1000;
      } catch (_) {
        return 0;
      }
    }
    const months = {
      'jan': 1,
      'feb': 2,
      'mar': 3,
      'apr': 4,
      'may': 5,
      'jun': 6,
      'jul': 7,
      'aug': 8,
      'sep': 9,
      'oct': 10,
      'nov': 11,
      'dec': 12,
    };
    final mon = months[m.group(2)!.toLowerCase()];
    if (mon == null) return 0;
    final day = int.parse(m.group(1)!);
    final year = int.parse(m.group(3)!);
    final hour = int.parse(m.group(4)!);
    final min = int.parse(m.group(5)!);
    final sec = int.parse(m.group(6)!);
    final off = m.group(7)!;
    var offsetMin = 0;
    if (off == 'GMT' || off == 'UTC') {
      offsetMin = 0;
    } else {
      final sign = off.startsWith('-') ? -1 : 1;
      final oh = int.parse(off.substring(1, 3));
      final om = int.parse(off.substring(3, 5));
      offsetMin = sign * (oh * 60 + om);
    }
    final utc = DateTime.utc(year, mon, day, hour, min, sec);
    return utc.subtract(Duration(minutes: offsetMin)).millisecondsSinceEpoch ~/
        1000;
  }

  String _decodeXml(String s) {
    return s
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&ndash;', '–')
        .replaceAll('&mdash;', '—')
        .trim();
  }

  String? _first(RegExp re, String body) => re.firstMatch(body)?.group(1);

  // ── Resolve feeds ─────────────────────────────────────────────────────────

  /// `rawSourceKey` is `livetv|<eid>`.
  Future<List<SportStreamSource>> resolveStreams(String rawSourceKey) async {
    final parts = rawSourceKey.split('|');
    if (parts.length < 2 || parts[0] != 'livetv') return const [];
    final eid = parts[1];

    final linksHtml = await _fetchLinks(eid);
    if (linksHtml == null) return const [];
    if (linksHtml.trim() == 'no_links' || !linksHtml.contains('show_webplayer')) {
      log('livetv: no_links for $eid');
      return const [];
    }

    final codes = parsePlayerChannels(linksHtml);
    log('livetv: $eid has ${codes.length} browser codes');

    final out = <SportStreamSource>[];
    var tried = 0;
    for (final ch in codes) {
      if (!_hlsTypes.contains(ch.type)) continue;
      if (tried >= 5) break;
      tried++;

      final m3u8 = await _resolveEmbedM3u8(ch, eid);
      if (m3u8 == null) continue;

      final playable = await _probePlaylist(m3u8);
      out.add(
        SportStreamSource(
          name: '${ch.type} ${ch.code}',
          url: m3u8,
          playable: playable,
          note: playable ? null : 'playlist empty or refused',
          headers: const {'Referer': 'https://livetv.sx/'},
        ),
      );
      // One solid feed is enough for auto-play; keep a couple of extras.
      if (out.length >= 3) break;
    }

    log('livetv: resolved ${out.length} playable feed(s) for $eid');
    return out;
  }

  Future<String?> _fetchLinks(String eid) async {
    try {
      final res = await _dio.post<List<int>>(
        renewLinksUrl,
        data: 'eid=$eid&lng=en',
        options: Options(
          responseType: ResponseType.bytes,
          contentType: 'application/x-www-form-urlencoded',
          headers: {
            'User-Agent': _browserUa,
            'X-Requested-With': 'XMLHttpRequest',
            'Referer': 'https://livetv.sx/enx/eventinfo/${eid}_/',
            'Accept': 'text/html,*/*',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) {
        log('livetv: renewlinks HTTP ${res.statusCode} for $eid');
        return null;
      }
      return utf8.decode(res.data!, allowMalformed: true);
    } catch (e) {
      log('livetv: renewlinks error $eid: $e');
      return null;
    }
  }

  /// One row from `show_webplayer('tvope','269469', eid, lid, ci, si)`.
  @visibleForTesting
  List<LivetvChannel> parsePlayerChannels(String html) {
    final re = RegExp(
      r"""show_webplayer\('([a-z0-9]+)',\s*'([^']+)',\s*(\d+),\s*(\d+),\s*(\d+),\s*(\d+)""",
    );
    final out = <LivetvChannel>[];
    final seen = <String>{};
    for (final m in re.allMatches(html)) {
      final type = m.group(1)!;
      final code = m.group(2)!;
      final key = '$type|$code';
      if (!seen.add(key)) continue;
      out.add(
        LivetvChannel(
          type: type,
          code: code,
          eid: m.group(3)!,
          lid: m.group(4)!,
          ci: m.group(5)!,
          si: m.group(6)!,
        ),
      );
    }
    out.sort((a, b) {
      final ah = _hlsTypes.contains(a.type) ? 0 : 1;
      final bh = _hlsTypes.contains(b.type) ? 0 : 1;
      return ah - bh;
    });
    return out;
  }

  /// Legacy two-tuple view used by older tests.
  @visibleForTesting
  List<(String, String)> parsePlayerCodes(String html) => [
    for (final c in parsePlayerChannels(html)) (c.type, c.code),
  ];

  /// Discover the live embed host from `webplayer2.php` (hosts rotate —
  /// tvp21 is gone; currently tvp26… — never hardcode), then pull the m3u8.
  Future<String?> _resolveEmbedM3u8(LivetvChannel ch, String eid) async {
    final embedBase = await _discoverEmbedBase(ch, eid);
    if (embedBase == null) return null;

    final url = embedBase;
    try {
      final res = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'User-Agent': _browserUa,
            'Referer': 'https://livetv.sx/enx/eventinfo/${eid}_/',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null || res.data!.isEmpty) {
        log('livetv: embed empty ${ch.type}/${ch.code} status=${res.statusCode}');
        return null;
      }
      final text = utf8.decode(res.data!, allowMalformed: true);
      final m =
          RegExp(r'"stream"\s*:\s*"([^"]+)"').firstMatch(text) ??
          RegExp(r'(//[^"\s]+index\.m3u8\?cst=[A-Za-z0-9]+)').firstMatch(text);
      if (m == null) {
        log('livetv: no stream key in embed ${ch.type}/${ch.code}');
        return null;
      }
      var s = m.group(1)!;
      if (s.startsWith('//')) s = 'https:$s';
      return s;
    } catch (e) {
      log('livetv: embed error ${ch.type}/${ch.code}: $e');
      return null;
    }
  }

  /// `webplayer2.php` page names the embed host serving this channel
  /// (`//emb.tvp26.xyz/p2p/?id=…`). Returns the full embed URL or null.
  Future<String?> _discoverEmbedBase(LivetvChannel ch, String eid) async {
    final qp =
        't=${ch.type}&c=${Uri.encodeComponent(ch.code)}&lang=en'
        '&eid=${ch.eid}&lid=${ch.lid}&ci=${ch.ci}&si=${ch.si}';
    try {
      final res = await _dio.get<List<int>>(
        '$webPlayer2Url?$qp',
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'User-Agent': _browserUa,
            'Referer': 'https://livetv.sx/enx/eventinfo/${eid}_/',
            'Accept': 'text/html,*/*',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) {
        log('livetv: webplayer2 HTTP ${res.statusCode} for ${ch.code}');
        return null;
      }
      final html = utf8.decode(res.data!, allowMalformed: true);
      final embed = parseEmbedUrl(html, ch.code);
      if (embed == null) {
        log('livetv: webplayer2 has no embed iframe for ${ch.code}');
        return null;
      }
      log('livetv: embed host for ${ch.code} → $embed');
      return embed;
    } catch (e) {
      log('livetv: webplayer2 error ${ch.code}: $e');
      return null;
    }
  }

  /// Extract `//emb.<host>/p2p/?id=<code>` from a webplayer2 page.
  @visibleForTesting
  String? parseEmbedUrl(String html, String code) {
    // Prefer iframe src that points at /p2p/ for this id.
    final re = RegExp(
      r'''src\s*=\s*["'](//[^"']+/p2p/\?id=[^"']+)["']''',
    );
    String? fallback;
    for (final m in re.allMatches(html)) {
      var u = m.group(1)!;
      if (u.startsWith('//')) u = 'https:$u';
      if (u.contains('id=$code')) return u;
      fallback ??= u;
    }
    // Bare host form without query built from any emb.* p2p path.
    final m2 = RegExp(r'''(//emb\.[a-z0-9.-]+/p2p/\?id=[^"']+)''')
        .firstMatch(html);
    if (m2 != null) {
      var u = m2.group(1)!;
      if (u.startsWith('//')) u = 'https:$u';
      return u;
    }
    return fallback;
  }

  /// Phase 0.4: playlist needs `cst=` as first query; body must be #EXTM3U.
  Future<bool> _probePlaylist(String m3u8) async {
    var url = m3u8;
    if (!url.contains('cst=')) {
      url += '${url.contains('?') ? '&' : '?'}cst=1';
    } else {
      // Ensure cst is the first query parameter (401 otherwise).
      final qIndex = url.indexOf('?');
      if (qIndex > 0) {
        final base = url.substring(0, qIndex + 1);
        final query = url.substring(qIndex + 1);
        final params = query.split('&');
        params.sort((a, b) {
          final ac = a.startsWith('cst=') ? 0 : 1;
          final bc = b.startsWith('cst=') ? 0 : 1;
          return ac - bc;
        });
        url = base + params.join('&');
      }
    }

    try {
      final res = await _dio.get<List<int>>(
        url,
        options: Options(
          responseType: ResponseType.bytes,
          headers: {
            'User-Agent': _browserUa,
            'Referer': 'https://livetv.sx/',
          },
        ),
      );
      if (res.statusCode != 200 || res.data == null) return false;
      final head = String.fromCharCodes(
        res.data!.length > 64
            ? res.data!.sublist(0, 64)
            : res.data!,
      );
      return head.contains('#EXTM3U');
    } catch (e) {
      log('livetv: playlist probe failed: $e');
      return false;
    }
  }
}
