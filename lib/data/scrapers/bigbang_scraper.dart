/// BigBang - Vidrift's `bigbang` provider (reached through 7movies.mn;
/// embed.vidrift.net). HLS per title, h264, multi-bitrate + multi-audio + VTT
/// subtitles, `2160p`→4K when a title carries it. Hidden real-WebView
/// (webview_flutter): render `<7movies>/movie/<id>/watch` |
/// `<7movies>/tv/<id>/watch?season=..&episode=..`, mint `playback-token`,
/// open `embed2/play#...&token=`, read `embedMeta` `bigbangUrl` (cdn=s3) +
/// `bigbangFallback` (cdn=pl) + `bigbangSubtitles`, else `GET /api/source/<path>`
/// or `/api/boot/` fallback. No P2P; direct HTTPS output only. Behavioral
/// reimplementation, not a copy.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'hidden_webview.dart';
import 'stream_scraper.dart';

class BigBangScraper implements StreamScraper {
  BigBangScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _embedParent = '7movies.mn';
  static const _siteBase = 'https://7movies.mn';
  static const _embedBase = 'https://embed.vidrift.net';
  static const _userAgent = kScraperUserAgent;

  @override
  String get id => 'bigbang';

  @override
  String get label => 'BigBang';

  @override
  bool get needsImdb => false;

  static String? _http(dynamic u) =>
      u is String && u.startsWith('http') ? u : null;

  /// `4K` / `1080p` / `720p` / `Auto` from the first master m3u8's RESOLUTION
  /// ladder, best-effort (6 s timeout); `Auto` on anything unreadable.
  Future<String> _maxRung(String url) async {
    try {
      final res = await _dio
          .get<String>(
            url,
            options: Options(
              responseType: ResponseType.plain,
              headers: {'User-Agent': _userAgent},
            ),
          )
          .timeout(const Duration(seconds: 6));
      if (res.statusCode != 200) return 'Auto';
      final master = res.data ?? '';
      var maxW = 0;
      var maxH = 0;
      for (final m in RegExp(
        r'RESOLUTION=(\d+)x(\d+)',
        caseSensitive: false,
      ).allMatches(master)) {
        final w = int.tryParse(m.group(1) ?? '') ?? 0;
        final h = int.tryParse(m.group(2) ?? '') ?? 0;
        if (w > maxW) maxW = w;
        if (h > maxH) maxH = h;
      }
      if (maxW >= 3840 || maxH >= 2160) return '4K';
      if (maxH >= 1080) return '1080p';
      if (maxH >= 720) return '720p';
      return 'Auto';
    } catch (_) {
      return 'Auto';
    }
  }

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final wv = HiddenWebView(userAgent: _userAgent);
    try {
      final kind = request.isTv ? 'tv' : 'movie';
      final isTv = request.isTv;
      final id = '${request.tmdbId}';
      final season = '${request.season ?? 1}';
      final episode = '${request.episode ?? 1}';

      final sourceTypePath = isTv ? 'tv/$id/$season/$episode' : 'movie/$id';
      final watchUrl = isTv
          ? '$_siteBase/tv/$id/watch?season=$season&episode=$episode'
          : '$_siteBase/movie/$id/watch';

      // 1) Render the 7movies watch page; establish origin + session + CF clearance.
      final opened = await wv.open(
        watchUrl,
        headers: const {'Referer': '$_siteBase/'},
      );
      if (!opened) return const [];
      await Future<void>.delayed(const Duration(seconds: 2));

      // 2) Mint a playback-token from the 7movies origin.
      final tokenRaw = await wv.evalJsAsync('''
(async () => {
  const r = await fetch('/api/playback-token', {
    method: 'POST',
    headers: {'Content-Type': 'application/json'},
    body: JSON.stringify({
      tmdbId: $id,
      type: '$kind',
      season: ${isTv ? season : '1'},
      episode: ${isTv ? episode : '1'}
    })
  });
  if (!r.ok) return '';
  const j = await r.json();
  return (j && j.token) ? j.token : '';
})()
''', timeout: const Duration(seconds: 15));
      final token = (tokenRaw ?? '').trim();
      if (token.length < 20) return const [];

      // 3) Open embed2 with token (no grant needed); referer = 7movies.
      final hashParams = <String, String>{
        'type': kind,
        'id': id,
        'source': '0',
        'provider': '',
        'mobileSheets': 'false',
        'fs': 'parent',
        'hide': 'episodes',
        'exit': '1',
        'autonext': '1',
        'autoskip': '0',
        'waitForGrant': '1',
        'attempt': '0',
        'token': token,
        if (isTv) ...{'season': season, 'episode': episode},
      };
      final hashQs = Uri(queryParameters: hashParams).query;
      final embedUrl = '$_embedBase/embed2/play#$hashQs';
      await wv.open(embedUrl, headers: const {'Referer': '$_siteBase/'});
      await Future<void>.delayed(const Duration(seconds: 5));

      // 4) Extract embedMeta; `/api/boot/` + `/api/source/` fallbacks.
      final metaRaw = await wv.evalJsAsync('''
(async () => {
  let m = window.embedMeta || {};
  let urls = [];
  if (m.bigbangUrl || m.bigbangFallback) {
    urls = [m.bigbangUrl, m.bigbangFallback].filter(u => typeof u === 'string' && u.startsWith('http'));
  }
  if (!m.bigbangUrl && !m.bigbangFallback && !urls.length) {
    // render-time manifest didn't land; /api/boot/ round trip
    try {
      const params = new URLSearchParams(window.__vidriftParams || {}); params.set('shell','1');
      const p = window.__vidriftPath || '';
      const res = await fetch(p.replace(/^\\/embed2\\//,'/api/boot/') + '?' + params.toString(), {
        credentials: 'include',
        headers: { 'x-embed-parent': '$_siteBase' }
      });
      if (res.ok) { const j = await res.json(); m = j.meta || j; }
    } catch (_) {}
  }
  let urls2 = [m.bigbangUrl, m.bigbangFallback].filter(u => typeof u === 'string' && u.startsWith('http'));
  if (!urls2.length && !urls.length) {
    // last resort: /api/source/<path> provider=bigbang
    try {
      const path = '$sourceTypePath';
      const parent = (m.parent && typeof m.parent === 'string') ? m.parent : '$_embedParent';
      const r = await fetch('/api/source/' + path +
        '?token=' + encodeURIComponent(m.playbackToken || '') +
        '&provider=bigbang&parent=' + encodeURIComponent(parent));
      if (r.ok) {
        const data = await r.json();
        const streams = Array.isArray(data.streams) ? data.streams : [];
        urls2 = streams.map(s => s.url || s.proxyUrl || '').filter(u => typeof u === 'string' && u.startsWith('http'));
      }
    } catch (_) {}
  }
  const all = [...urls, ...urls2].filter(u => typeof u === 'string' && u.startsWith('http'));
  return JSON.stringify({ urls: [...new Set(all)] });
})()
''', timeout: const Duration(seconds: 20));

      var urls = <String>[];
      if (metaRaw != null && metaRaw.isNotEmpty) {
        try {
          final j = jsonDecode(metaRaw);
          if (j is Map && j['urls'] is List) {
            urls = [
              for (final u in j['urls'] as List)
                if (_http(u) != null) u as String,
            ];
          }
        } catch (_) {}
      }
      if (urls.isEmpty) return const [];

      final quality = await _maxRung(urls.first);
      final out = <ScrapedSource>[];
      final picked = urls.take(2).toList();
      for (var i = 0; i < picked.length; i++) {
        out.add(
          ScrapedSource(
            provider: 'BigBang ${i + 1}',
            title: quality,
            url: picked[i],
            headers: {'User-Agent': _userAgent},
          ),
        );
      }
      return out;
    } catch (e) {
      log('scraper bigbang: $e');
      return const [];
    } finally {
      await wv.dispose();
    }
  }
}
