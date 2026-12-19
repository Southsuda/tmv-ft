/// CineLite - cinelite.st frontend over the api.mycinebackendfuckoff.site embed
/// server. Aggregates per-server HLS/MP4/DASH streams (`/provider/<server>`,
/// ~17 servers incl. FebBox when tokenized) and per-quality full-file downloads
/// (`/downloads`, MP4 + MKV, up to 2160p/4K, per-source, multi-language).
/// Subtitles on `/subtitles` are left to this app's subtitle pipeline. No P2P:
/// output is direct HTTPS only - `magnet`/`infoHash`/torrent URLs are dropped.
///
/// Gating: `x-cinelite-clearance`, minted by Cloudflare Turnstile. Best-effort:
/// [CineliteScraper] tries to read a clearance token from a hidden WebView
/// rendering embed.cinelite.xyz (the site solves Turnstile itself); when no
/// token can be minted the source returns [] and harms nothing else. Bound to
/// User-Agent + origin + IP; API calls reuse the UA the probe page used.
/// Behavioral reimplementation, not a copy.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'hidden_webview.dart';
import 'stream_scraper.dart';

class CineliteScraper implements StreamScraper {
  CineliteScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _api = 'https://api.mycinebackendfuckoff.site';
  static const _embedOrigin = 'https://embed.cinelite.xyz';
  static const _userAgent = kScraperUserAgent;

  static const _baseReqHeaders = <String, String>{
    'Referer': '$_embedOrigin/',
    'Origin': _embedOrigin,
  };

  /// Servers to skip: account-token-only, duplicates, none-content.
  static const _skipServers = <String>{'febbox', 'febbox-1', 'vault-1', 'vyla'};

  static const _fallbackServers = <String>[
    'vault',
    'fbx',
    'ant',
    'neb',
    'vm',
    'framex',
    'bkfy',
    'chill',
    'watchout',
    'cj',
    'driftly',
    'bb',
    'prism',
    'thugtv',
    'kisskh',
    'vidly',
  ];

  static const _clearanceTtl = Duration(minutes: 12);
  static const _clearanceStorageKey = 'cinelite_cf_clearance';

  String? _clearance;
  DateTime? _clearanceAt;

  @override
  String get id => 'cinelite';

  @override
  String get label => 'CineLite';

  @override
  bool get needsImdb => false;

  // ---------- clearance ----------

  static bool clearanceNotExpired(String token) {
    try {
      final parts = token.split('.');
      if (parts.length != 2) return false;
      var b64 = parts[0].replaceAll('-', '+').replaceAll('_', '/');
      final pad = b64.length % 4;
      if (pad != 0) b64 += '=' * (4 - pad);
      final decoded = utf8.decode(base64Decode(b64));
      final expMs = int.tryParse(decoded.split(':').first) ?? 0;
      return DateTime.now().millisecondsSinceEpoch < expMs - 30000;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _getClearance({bool force = false}) async {
    if (!force &&
        _clearance != null &&
        _clearanceAt != null &&
        DateTime.now().difference(_clearanceAt!) < _clearanceTtl &&
        clearanceNotExpired(_clearance!)) {
      return _clearance;
    }
    final minted = await _mintClearance();
    if (minted != null) {
      _clearance = minted;
      _clearanceAt = DateTime.now();
    }
    return minted;
  }

  /// Best-effort Turnstile clearance: render the embed in a hidden WebView and
  /// read the token the site itself stores (`localStorage[key]`, then
  /// `sessionStorage[key]`) once its Turnstile widget has run.
  Future<String?> _mintClearance() async {
    final wv = HiddenWebView(userAgent: _userAgent);
    try {
      final ok = await wv.open('$_embedOrigin/969681');
      if (!ok) return null;
      // Turnstile `interaction-only` may render a checkbox we cannot click;
      // residential phones usually auto-pass. Wait up to ~25 s like upstream.
      const rounds = 25;
      for (var i = 0; i < rounds; i++) {
        await Future<void>.delayed(const Duration(seconds: 1));
        final tok = await wv.evalJsAsync(
          "(localStorage.getItem('$_clearanceStorageKey') || sessionStorage.getItem('$_clearanceStorageKey') || '')",
          timeout: const Duration(seconds: 3),
        );
        if (tok != null && tok.isNotEmpty) {
          if (clearanceNotExpired(tok)) return tok;
          return tok; // server decides; don't drop a token we cannot parse
        }
      }
      return null;
    } catch (e) {
      log('scraper cinelite: clearance mint failed: $e');
      return null;
    } finally {
      await wv.dispose();
    }
  }

  // ---------- API ----------

  Future<dynamic> _apiJson(
    String pathWithQuery, {
    bool retryOnTurnstile = true,
  }) async {
    final clearance = await _getClearance();
    if (clearance == null || clearance.isEmpty) return null;
    final res = await _dio
        .get<String>(
          _api + pathWithQuery,
          options: Options(
            responseType: ResponseType.plain,
            headers: {
              ..._baseReqHeaders,
              'User-Agent': _userAgent,
              'x-cinelite-clearance': clearance,
            },
          ),
        )
        .timeout(const Duration(seconds: 15));
    final status = res.statusCode ?? 0;
    if (status == 403) {
      dynamic body;
      try {
        body = jsonDecode(res.data ?? '');
      } catch (_) {}
      final code = body is Map ? body['code']?.toString() : null;
      if (code == 'TURNSTILE_REQUIRED' || code == 'TURNSTILE_INVALID') {
        _clearance = null;
        _clearanceAt = null;
        if (retryOnTurnstile) {
          final again = await _getClearance(force: true);
          if (again != null && again.isNotEmpty) {
            return _apiJson(pathWithQuery, retryOnTurnstile: false);
          }
        }
      }
      return null;
    }
    if (status < 200 || status >= 300) return null;
    try {
      return jsonDecode(res.data ?? '');
    } catch (_) {
      return null;
    }
  }

  // ---------- mapping ----------

  /// No P2P / no non-HTTPS / no torrent, ever.
  static String? streamUrl(dynamic u) {
    if (u is! String || !u.startsWith('http')) return null;
    if (RegExp(
      r'^(magnet|stremio|torrent|srt|acestream):',
      caseSensitive: false,
    ).hasMatch(u))
      return null;
    if (RegExp(r'\.torrent(\?|$)', caseSensitive: false).hasMatch(u))
      return null;
    return u;
  }

  static String _labelOf(String q) {
    final s = q.toLowerCase();
    if (s.contains('4k') || s.contains('2160')) return '4K';
    for (final n in ['1440', '1080', '720', '480', '360']) {
      if (s.contains(n)) return '${n}p';
    }
    return '';
  }

  /// Upstream type hint; transport auto-detects (HLS/DASH/MP4 suffix).
  static String mapType(String? format, String? type, String url) {
    final s = (format ?? type ?? '').toLowerCase();
    if (s == 'hls' || s == 'm3u8' || s == 'm3u') return 'hls';
    if (s == 'dash' || s == 'mpd') return 'dash';
    if (s == 'mp4') return 'mp4';
    if (s == 'mkv') return 'mkv';
    if (url.contains('.m3u8')) return 'hls';
    if (url.contains('.mpd')) return 'dash';
    if (url.contains('.mkv')) return 'mkv';
    return 'mp4';
  }

  static String qualityOf(String? raw, String? fallbackName) {
    if (raw != null && raw.toLowerCase() == '4k') return '4K';
    final a = _labelOf(raw ?? '');
    if (a.isNotEmpty) return a;
    final b = _labelOf(fallbackName ?? '');
    if (b.isNotEmpty) return b;
    if (raw != null && raw.isNotEmpty) return raw;
    return 'Auto';
  }

  static Map<String, String> _stringHeaders(dynamic v) {
    final out = <String, String>{};
    if (v is Map) {
      for (final e in v.entries) {
        final val = e.value;
        if (val == null) continue;
        if (val is String || val is num || val is bool)
          out['${e.key}'] = '$val';
      }
    }
    return out;
  }

  // ---------- providers ----------

  Future<List<ScrapedSource>> _scrapeServer(
    String server,
    Map<String, String> providerParams,
  ) async {
    final params = Map<String, String>.of(providerParams)..['v'] = '4';
    final query = Uri(queryParameters: params).query;
    final j = await _apiJson('/provider/${Uri.encodeComponent(server)}?$query');
    final srcsRaw = (j is Map && j['sources'] is List)
        ? j['sources'] as List
        : const [];
    final out = <ScrapedSource>[];
    for (final srcRaw in srcsRaw) {
      if (srcRaw is! Map) continue;
      final src = srcRaw.cast<String, dynamic>();
      final url = streamUrl(src['url']);
      if (url == null) continue;
      if (truthy(src['scramble']))
        continue; // provider-scrambled segments need their own unwrapping
      if (truthy(src['infoHash']) || truthy(src['magnet'])) continue;
      final titleRaw = src['title'];
      final title = (titleRaw is String && titleRaw.isNotEmpty)
          ? titleRaw
          : server;
      final serverName =
          (src['server'] is String && (src['server'] as String).isNotEmpty)
          ? src['server'] as String
          : server;
      final quality = src['is4k'] == true
          ? '4K'
          : qualityOf(src['quality']?.toString(), title);
      out.add(
        ScrapedSource(
          provider: 'CineLite $serverName',
          title: quality,
          url: url,
          headers: {
            'User-Agent': _userAgent,
            ..._stringHeaders(src['headers']),
          },
        ),
      );
    }
    return out;
  }

  Future<List<ScrapedSource>> _scrapeDownloads(
    Map<String, String> paramsBase,
  ) async {
    final query = Uri(queryParameters: paramsBase).query;
    final j = await _apiJson('/downloads?$query');
    final files = (j is Map && j['files'] is List)
        ? j['files'] as List
        : const [];
    final out = <ScrapedSource>[];
    for (final fRaw in files) {
      if (fRaw is! Map) continue;
      final f = fRaw.cast<String, dynamic>();
      final url = streamUrl(f['url']);
      if (url == null) continue;
      final source =
          (f['source'] is String && (f['source'] as String).isNotEmpty)
          ? f['source'] as String
          : 'Downloads';
      final size = f['size'];
      final sizeSuffix = (size is String && size.isNotEmpty) ? ' - $size' : '';
      final type = f['type']?.toString();
      final langs = f['languages'];
      final langTag = (langs is List && langs.isNotEmpty)
          ? ' (${langs.take(4).join(', ')})'
          : '';
      out.add(
        ScrapedSource(
          provider: 'CineLite $source$sizeSuffix$langTag',
          title: qualityOf(f['quality']?.toString(), type),
          url: url,
          headers: {'User-Agent': _userAgent, ..._stringHeaders(f['headers'])},
        ),
      );
    }
    return out;
  }

  // ---------- main ----------

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final kind = request.isTv ? 'tv' : 'movie';
      final isTv = request.isTv;
      var title = (request.title?.trim().isNotEmpty ?? false)
          ? request.title!.trim()
          : 'Media';
      var year = request.year?.trim();

      // Backfill title/year from shared metadata when the caller has none.
      if (title == 'Media' || year == null || year.isEmpty) {
        final meta = await fetchDbMeta(_dio, request.tmdbId, isTv);
        if (title == 'Media' && meta.title.isNotEmpty) title = meta.title;
        if ((year == null || year.isEmpty) && meta.year.isNotEmpty)
          year = meta.year;
      }

      final season = '${request.season ?? 1}';
      final episode = '${request.episode ?? 1}';
      final tmdb = '${request.tmdbId}';

      final paramsBase = <String, String>{'id': tmdb, 'type': kind};
      if (title.isNotEmpty) paramsBase['title'] = title;
      if (year != null && year.isNotEmpty) paramsBase['year'] = year;
      if (isTv) {
        paramsBase['season'] = season;
        paramsBase['episode'] = episode;
      }

      // which servers exist
      var serverIds = <String>[];
      final serversRaw = await _apiJson('/servers?v=4');
      if (serversRaw is Map) {
        final providers = serversRaw['providers'];
        final flat = <String>[];
        if (providers is List) {
          for (final p in providers) {
            if (p is! Map) continue;
            final pServers = p['servers'];
            if (pServers is! List) continue;
            for (final s in pServers) {
              if (s is! Map) continue;
              final sid = s['id'];
              if (sid == null || '$sid'.isEmpty) continue;
              flat.add('$sid'.toLowerCase());
            }
          }
        }
        serverIds = flat.toSet().toList()..removeWhere(_skipServers.contains);
        final orderRaw = serversRaw['order'];
        if (orderRaw is List && orderRaw.isNotEmpty) {
          final order = [for (final x in orderRaw) '$x'.toLowerCase()];
          int idx(String x) {
            final i = order.indexOf(x);
            return i < 0 ? 999 : i;
          }

          serverIds.sort((a, b) => idx(a) - idx(b));
        }
      }
      if (serverIds.isEmpty) serverIds = List<String>.of(_fallbackServers);

      final providerParams = <String, String>{'id': tmdb};
      if (isTv) {
        providerParams['season'] = season;
        providerParams['episode'] = episode;
      }

      final serverResultsFuture = Future.wait(
        serverIds.map(
          (s) => _scrapeServer(
            s,
            providerParams,
          ).catchError((Object _) => const <ScrapedSource>[]),
        ),
      );
      final downloadsFuture = _scrapeDownloads(paramsBase)
          .catchError((Object _) => const <ScrapedSource>[]);
      final serverResults = await serverResultsFuture;
      final downloads = await downloadsFuture;

      final seen = <String>{};
      final out = <ScrapedSource>[];
      for (final list in serverResults) {
        for (final f in list) {
          if (seen.contains(f.url)) continue;
          seen.add(f.url);
          out.add(f);
        }
      }
      for (final f in downloads) {
        if (seen.contains(f.url)) continue;
        seen.add(f.url);
        out.add(f);
      }
      return out;
    } catch (e) {
      log('scraper cinelite: $e');
      return const [];
    }
  }
}
