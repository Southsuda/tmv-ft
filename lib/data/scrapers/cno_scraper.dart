/// CNO — 50 numbered single-title servers.
///
/// ```text
/// GET https://cno.to/api/s/{1..50}/movie/{tmdb}?v=3
/// GET https://cno.to/api/s/{1..50}/tv/{tmdb}/{s}/{e}
///   → HLS master | {"url"|"file"|"stream"} | {"error": …}
/// ```
///
/// Each server either has the title or it doesn't; the answer shape tells
/// which. All 50 are asked at once and whatever answers playable wins —
/// the registry timeout bounds the stragglers.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class CnoScraper implements StreamScraper {
  CnoScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://cno.to';
  static const _servers = 50;

  static const _headers = {
    'Referer': 'https://cno.to/',
    'Origin': 'https://cno.to',
  };

  static const _playbackHeaders = {
    'Referer': 'https://cno.to/',
    'Origin': 'https://cno.to',
  };

  @override
  String get id => 'cno';

  @override
  String get label => 'CNO';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final results = await Future.wait(
      [for (var n = 1; n <= _servers; n++) _one(n, request)],
    );
    final out = [for (final s in results) if (s != null) s];
    if (out.isNotEmpty) log('scraper cno: ${out.length} stream(s)');
    return out;
  }

  Future<ScrapedSource?> _one(int n, ScrapeRequest req) async {
    final url = req.isTv
        ? '$_base/api/s/$n/tv/${req.tmdbId}/${req.season ?? 1}/${req.episode ?? 1}'
        : '$_base/api/s/$n/movie/${req.tmdbId}?v=3';
    try {
      final raw = await fetchText(_dio, url, headers: _headers);
      if (raw == null || raw.isEmpty || raw.contains('"error":')) {
        return null;
      }
      return parseCnoResponse(n, raw);
    } catch (e) {
      log('scraper cno/$n: $e');
      return null;
    }
  }
}

/// Pure parser for one server's answer. HLS masters yield the first variant
/// (with its resolution as quality); JSON answers yield `url`/`file`/`stream`.
ScrapedSource? parseCnoResponse(int n, String raw) {
  if (raw.contains('#EXTM3U')) {
    final lines = raw.split('\n');
    String? streamUrl;
    var quality = 'Auto';
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      if (line.startsWith('#EXT-X-STREAM-INF:')) {
        final m = RegExp(r'RESOLUTION=(\d+x\d+)').firstMatch(line);
        if (m != null) quality = m[1]!;
        final next = i + 1 < lines.length ? lines[i + 1].trim() : '';
        if (next.isNotEmpty && !next.startsWith('#')) {
          streamUrl = next;
          break;
        }
      }
    }
    streamUrl ??= lines
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .firstOrNull;
    if (streamUrl == null) return null;
    if (streamUrl.startsWith('/')) streamUrl = '${CnoScraper._base}$streamUrl';
    if (!streamUrl.startsWith('http')) return null;
    return ScrapedSource(
      provider: 'CNO · Server $n',
      title: quality,
      url: streamUrl,
      headers: CnoScraper._playbackHeaders,
    );
  }
  dynamic json;
  try {
    json = _decodeJson(raw);
  } catch (_) {
    return null;
  }
  if (json is! Map) return null;
  final u = firstString(json, ['url', 'file', 'stream']);
  if (!u.startsWith('http')) return null;
  final q = firstString(json, ['quality']);
  return ScrapedSource(
    provider: 'CNO · Server $n',
    title: q.isEmpty ? 'Auto' : q,
    url: u,
    headers: CnoScraper._playbackHeaders,
  );
}

dynamic _decodeJson(String raw) {
  // Kept local: cipher_bridge has no raw-JSON helper and this is the only
  // caller that parses a body which may not be JSON at all.
  var start = raw.indexOf('{');
  var end = raw.lastIndexOf('}');
  if (start < 0 || end <= start) {
    start = raw.indexOf('[');
    end = raw.lastIndexOf(']');
  }
  if (start < 0 || end <= start) throw const FormatException('not json');
  return jsonDecode(raw.substring(start, end + 1));
}
