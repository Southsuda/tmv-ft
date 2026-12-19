/// Torrentio (`s.torrentio.to`) — the Stremio addon's stream endpoint, served
/// as Server-Sent Events.
///
/// ```text
/// GET https://s.torrentio.to/v1/sources/stream?type=movie&id={tmdb}
/// GET https://s.torrentio.to/v1/sources/stream?type=tv&id={tmdb}&s=&e=
///     Accept: text/event-stream
///     data: {"sources":[{"url","quality","provider":{"name"},"type"}],"provider":…}
/// ```
///
/// Every `data:` line carries a batch of already-signed play URLs. Ported from
/// the VyseTV reference (`torrentio.js`); the endpoint is bound to the vidplay
/// front, hence its Origin/Referer on both the request and the playback.
library;

import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class TorrentioScraper implements StreamScraper {
  TorrentioScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://s.torrentio.to';
  static const _front = 'https://stream.vidplay.to';

  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/157.0.0.0 Safari/537.36 Edg/157.0.0.0';

  static const playbackHeaders = {
    'User-Agent': _ua,
    'Referer': '$_front/',
    'Origin': _front,
  };

  static const _requestHeaders = {
    'User-Agent': _ua,
    'Accept': 'text/event-stream',
    'Accept-Language': 'en-US,en;q=0.9',
    'Origin': _front,
    'Referer': '$_front/',
    'Connection': 'keep-alive',
  };

  @override
  String get id => 'torrentio';

  @override
  String get label => 'Torrentio';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final path = request.isTv
        ? '/v1/sources/stream?type=tv&id=${request.tmdbId}'
            '&s=${request.season ?? 1}&e=${request.episode ?? 1}'
        : '/v1/sources/stream?type=movie&id=${request.tmdbId}';
    // The endpoint is an SSE feed that stays open: a normal buffered GET waits
    // for a close that never comes (dio's receive timeout killed it at 6 s).
    // Read the stream, stop at the first batch with sources, then cancel.
    Response<ResponseBody>? res;
    try {
      res = await _dio.get<ResponseBody>(
        '$_base$path',
        options: Options(
          headers: _requestHeaders,
          responseType: ResponseType.stream,
          receiveTimeout: const Duration(seconds: 15),
        ),
      );
      if ((res.statusCode ?? 0) != 200 || res.data == null) return const [];

      final buffer = StringBuffer();
      final done = Completer<void>();
      final sub = res.data!.stream.listen(
        (chunk) {
          buffer.write(utf8.decode(chunk, allowMalformed: true));
          final found = parseTorrentioSse(buffer.toString());
          if (found.isNotEmpty && !done.isCompleted) done.complete();
          if (buffer.length > 512 * 1024 && !done.isCompleted) done.complete();
        },
        onError: (Object e) {
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await done.future.timeout(
        const Duration(seconds: 12),
        onTimeout: () {},
      );
      await sub.cancel();

      final found = parseTorrentioSse(buffer.toString());
      if (found.isNotEmpty) {
        log('scraper torrentio: ${found.length} stream(s)');
      }
      return found;
    } catch (e) {
      log('scraper torrentio: $e');
      return const [];
    } finally {
      // dio closes the response when the subscription is cancelled.
    }
  }
}

/// Parses the SSE body: each `data: {…}` line may carry `sources[]`. Stops at
/// the first batch that yields something, like the reference does — the addon
/// repeats the same list on later events.
List<ScrapedSource> parseTorrentioSse(String body) {
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final line in const LineSplitter().convert(body)) {
    final t = line.trim();
    if (!t.startsWith('data: ')) continue;
    dynamic data;
    try {
      data = json.decode(t.substring(6));
    } catch (_) {
      continue;
    }
    if (data is! Map) continue;
    final sources = data['sources'];
    if (sources is! List) continue;
    for (final src in sources) {
      if (src is! Map) continue;
      final url = src['url'];
      if (url is! String || url.isEmpty) continue;
      if (!seen.add(url)) continue;
      final provider = _str(src['provider'] is Map ? src['provider']['name'] : null) ??
          _str(data['provider'] is Map ? data['provider']['name'] : null) ??
          'Server';
      final raw = _str(src['quality']) ?? 'Auto';
      final quality = RegExp(r'^\d+$').hasMatch(raw) ? '${raw}p' : raw;
      out.add(
        ScrapedSource(
          provider: 'Torrentio',
          title: '$quality · $provider',
          url: url,
          headers: TorrentioScraper.playbackHeaders,
        ),
      );
    }
    if (out.isNotEmpty) break;
  }
  return out;
}

String? _str(dynamic v) {
  if (v == null) return null;
  final s = '$v'.trim();
  return s.isEmpty ? null : s;
}
