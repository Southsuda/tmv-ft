/// Hosted embed-server resolve: the same walk the web embed player uses,
/// consumed over `/api/events.json` polling.
///
/// Why hosted: several chains only complete reliably server-side (Cinejoy's
/// seal/decrypt round-trips, Addic7ed's DoH-pinned socket, Chrome-
/// fingerprint-gated hosts, Polaris's PNG-hidden segments) — from the phone
/// they intermittently time out. The server resolves once, caches the
/// session for 6 h (repeat opens replay instantly), and hands back relay
/// URLs whose bytes it fetches with the right headers. Local Dart scrapers
/// remain as fallback when the embed server is unreachable.
///
/// Transport: `/api/events.json?since=N` polling instead of SSE — the server
/// keeps one shared session per title, so polling ends whenever our collect
/// budget does and the next pass (fallback/deep sweep) replays the rest.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class EmbedResolveScraper implements StreamScraper {
  EmbedResolveScraper({
    Dio? dio,
    this.base = 'https://embed.tush.my.id',
    this.collectBudget = const Duration(seconds: 20),
    this.pollInterval = const Duration(milliseconds: 1500),
  }) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  /// Embed server origin. Empty disables the source.
  final String base;

  /// How long one scrape() collects events before returning what it has.
  /// The registry's first pass caps at 12 s regardless (partial discarded);
  /// the fallback (25 s) and deep-sweep (30 s) passes get a fuller walk
  /// from 20 s, and once the server session is done every pass replays it
  /// instantly.
  final Duration collectBudget;
  final Duration pollInterval;

  @override
  String get id => 'embed';

  @override
  String get label => 'Embed Server';

  @override
  bool get needsImdb => false;

  /// Server source ids whose app-side canonical id differs.
  static const _idAliases = {
    'framextv': 'framex',
    '3eyedraven': 'threeyedraven',
  };

  static const _reverseAliases = {
    'framex': 'framextv',
    'threeyedraven': '3eyedraven',
  };

  static String mapSourceId(String sourceId) =>
      _idAliases[sourceId] ?? sourceId;

  static String serverSourceId(String appId) =>
      _reverseAliases[appId] ?? appId;

  static String _absolutize(String url, String base) {
    if (url.startsWith('http://') || url.startsWith('https://')) return url;
    if (url.startsWith('/')) return '$base$url';
    return url;
  }

  /// One playable-stream event → a [ScrapedSource], or null when unusable.
  static ScrapedSource? fromPlayable(Map<String, dynamic> s, String base) {
    final playUrl = (s['playUrl'] as String?)?.trim() ?? '';
    if (playUrl.isEmpty) return null;
    final url = _absolutize(playUrl, base);
    if (!url.startsWith('http')) return null;

    final sourceName = (s['sourceName'] as String?)?.trim() ?? '';
    final server = (s['server'] as String?)?.trim() ?? '';
    final provider = server.isEmpty
        ? (sourceName.isEmpty ? 'Embed Server' : sourceName)
        : (server.startsWith(sourceName) || sourceName.isEmpty
              ? server
              : '$sourceName $server');

    final quality = (s['quality'] as String?)?.trim() ?? '';
    final audio = (s['audio'] as String?)?.trim() ?? '';
    final type = (s['type'] as String?)?.trim() ?? '';
    var title = quality.isNotEmpty
        ? quality
        : (type == 'dash' ? 'DASH' : 'Auto');
    if (audio.isNotEmpty) title = '$title $audio';

    final mimeType = switch (type.toLowerCase()) {
      'hls' => 'application/x-mpegURL',
      'dash' => 'application/dash+xml',
      _ => null,
    };

    final subs = <({String lang, String url})>[];
    final rawSubs = s['subtitles'];
    if (rawSubs is List) {
      for (final sub in rawSubs) {
        if (sub is! Map) continue;
        final subUrl = _absolutize((sub['url'] ?? '').toString().trim(), base);
        if (!subUrl.startsWith('http')) continue;
        final lang = (sub['lang'] ?? 'en').toString().trim();
        subs.add((lang: lang.isEmpty ? 'en' : lang, url: subUrl));
      }
    }

    final sourceId = (s['sourceId'] as String?)?.trim() ?? '';
    return ScrapedSource(
      provider: provider,
      title: title,
      url: url,
      mimeType: mimeType,
      // No headers: the relay sends the upstream's own, server-side.
      scraperId: sourceId.isEmpty ? 'embed' : mapSourceId(sourceId),
      subtitles: subs,
    );
  }

  /// Parses one `data: {...}` SSE line from `/api/events`.
  static ({ScrapedSource? source, bool verified, bool done})? parseSseLine(
    String line, {
    required String base,
  }) {
    final trimmed = line.trim();
    if (!trimmed.startsWith('data:')) return null;
    final payload = trimmed.substring(5).trim();
    if (payload.isEmpty) return null;
    try {
      final raw = jsonDecode(payload);
      if (raw is! Map) return null;
      final kind = raw['kind'];
      if (kind == 'done') {
        return (source: null, verified: false, done: true);
      }
      if (kind == 'stream') {
        final stream = raw['stream'];
        if (stream is! Map) return null;
        final playable = stream.cast<String, dynamic>();
        final source = fromPlayable(playable, base);
        if (source == null) return null;
        return (
          source: source,
          verified: playable['verified'] == true,
          done: false,
        );
      }
    } catch (_) {}
    return null;
  }

  /// Real-time SSE stream from `GET /api/events`. Yields each stream as soon as
  /// the server verifies or emits it; falls back once to `/api/events.json`
  /// polling if SSE fails before yielding any stream.
  Stream<({ScrapedSource source, bool verified})> resolveStream(
    ScrapeRequest request,
  ) async* {
    if (base.isEmpty) return;
    final tmdb = request.tmdbId;
    if (tmdb <= 0) return;

    final query = <String, String>{
      'tmdb': '$tmdb',
      'type': request.isTv ? 'tv' : 'movie',
      'mode': 'all',
      if (request.isTv) ...{
        'season': '${request.season ?? 1}',
        'episode': '${request.episode ?? 1}',
      },
    };
    final uri = Uri.parse('$base/api/events').replace(queryParameters: query);

    var emittedCount = 0;
    final seenUrls = <String>{};
    try {
      final res = await _dio.get<ResponseBody>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.stream,
          headers: const {
            'Accept': 'text/event-stream',
            'Accept-Encoding': 'identity',
          },
          connectTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 45),
          sendTimeout: const Duration(seconds: 8),
        ),
      );
      final body = res.data;
      if (body != null) {
        final lines = utf8.decoder
            .bind(body.stream)
            .transform(const LineSplitter());
        await for (final line in lines) {
          final ev = parseSseLine(line, base: base);
          if (ev == null) continue;
          if (ev.done) break;
          final src = ev.source;
          if (src != null && (seenUrls.add(src.url) || ev.verified)) {
            emittedCount++;
            yield (source: src, verified: ev.verified);
          }
        }
      }
    } catch (e) {
      log('scraper embed SSE error: $e');
    }

    if (emittedCount == 0) {
      final fallback = await scrape(request);
      for (final s in fallback) {
        if (seenUrls.add(s.url)) {
          yield (source: s, verified: true);
        }
      }
    }
  }

  /// Re-signs a single expired source (`GET /api/resolve?mode=first&src=...`).
  Future<ScrapedSource?> resignSource(
    ScrapeRequest request,
    String sourceId,
  ) async {
    if (base.isEmpty || request.tmdbId <= 0 || sourceId.isEmpty) return null;
    final srvId = serverSourceId(sourceId);
    final query = <String, String>{
      'tmdb': '${request.tmdbId}',
      'type': request.isTv ? 'tv' : 'movie',
      'mode': 'first',
      'src': srvId,
      if (request.isTv) ...{
        'season': '${request.season ?? 1}',
        'episode': '${request.episode ?? 1}',
      },
    };
    final uri = Uri.parse('$base/api/resolve').replace(queryParameters: query);
    final res = await fetchDynamic(
      _dio,
      uri.toString(),
      headers: const {'Accept': 'application/json'},
      timeout: const Duration(seconds: 12),
    );
    if (res is! Map) return null;
    final raw = res['streams'];
    if (raw is! List || raw.isEmpty) return null;

    Map<String, dynamic>? best;
    for (final item in raw) {
      if (item is! Map) continue;
      final m = item.cast<String, dynamic>();
      if (m['verified'] == true) {
        best = m;
        break;
      }
      best ??= m;
    }
    if (best == null) return null;
    return fromPlayable(best, base);
  }

  /// Folds one page of session events into [byUrl] (later verified copies
  /// replace earlier unverified ones for the same playUrl). Returns the
  /// server's next offset and whether the session is done.
  static ({int next, bool done}) foldEvents(
    List<dynamic> events,
    Map<String, ScrapedSource> byUrl, {
    required String base,
  }) {
    var next = 0;
    var done = false;
    for (final raw in events) {
      next++;
      if (raw is! Map) continue;
      final kind = raw['kind'];
      if (kind == 'done') {
        done = true;
      } else if (kind == 'stream') {
        final stream = raw['stream'];
        if (stream is! Map) continue;
        final playable = stream.cast<String, dynamic>();
        final source = fromPlayable(playable, base);
        if (source == null) continue;
        final verified = playable['verified'] == true;
        final existing = byUrl[source.url];
        if (existing == null || verified) byUrl[source.url] = source;
      }
    }
    return (next: next, done: done);
  }

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    if (base.isEmpty) return const [];
    final tmdb = request.tmdbId;
    if (tmdb <= 0) return const [];

    final query = <String, String>{
      'tmdb': '$tmdb',
      'type': request.isTv ? 'tv' : 'movie',
      'mode': 'all',
      if (request.isTv) ...{
        'season': '${request.season ?? 1}',
        'episode': '${request.episode ?? 1}',
      },
    };

    final byUrl = <String, ScrapedSource>{};
    final stopwatch = Stopwatch()..start();
    var since = 0;
    var failures = 0;
    var polls = 0;
    var lastEventCount = 0;
    while (true) {
      polls++;
      final uri = Uri.parse('$base/api/events.json')
          .replace(queryParameters: {...query, 'since': '$since'});
      final page = await fetchDynamic(
        _dio,
        uri.toString(),
        headers: const {'Accept': 'application/json'},
        timeout: const Duration(seconds: 6),
      );
      if (page is! Map) {
        failures++;
        if (failures >= 2 || byUrl.isNotEmpty) break;
      } else {
        failures = 0;
        final events = (page['events'] as List?) ?? const [];
        lastEventCount = events.length;
        final folded = foldEvents(events.cast<dynamic>(), byUrl, base: base);
        since = (page['next'] as num?)?.toInt() ?? since + folded.next;
        if (folded.done || page['done'] == true) break;
      }
      if (stopwatch.elapsed >= collectBudget) break;
      await Future<void>.delayed(pollInterval);
      if (stopwatch.elapsed >= collectBudget) break;
    }

    final out = byUrl.values.toList();
    log(
      'scraper embed: ${out.length} stream(s) via $base '
      '(polls=$polls failures=$failures lastEvents=$lastEventCount since=$since)',
    );
    return out;
  }
}
