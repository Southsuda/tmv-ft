/// VidZee (`player.vidzee.wtf`) — extracted to a direct HLS URL, no browser.
///
/// The embed is a React SPA whose player chunk is obfuscated, but it talks to a
/// plain JSON API:
///
/// ```
/// GET https://core.vidzee.wtf/streams/movie/{tmdb}?s=dcloud&e=0
/// GET https://core.vidzee.wtf/streams/tv/{tmdb}/{season}/{episode}?s=dcloud&e=0
///   → {"language":"Auto","url":"https://cdn2.fastcloud.live/movie/<t>/….m3u8",
///      "headers":{}}
/// ```
///
/// `e=1` returns the same payload base64'd and encrypted (that is what their
/// player decodes); `e=0` returns it in clear, which is why this needs no cipher
/// reimplementation at all.
///
/// The CDN then requires the player origin: without it the playlist answers
/// `403`, with `Referer: https://player.vidzee.wtf/` it answers
/// `200 application/vnd.apple.mpegurl` and the segments are ordinary MPEG-TS
/// (sync byte `0x47` every 188 bytes, `Range` honoured → seeking works). Only
/// the segment `content-type` is a disguise (`image/jpeg`, `application/xml`);
/// mpv sniffs the bytes, so nothing needs unwrapping.
///
/// Verified live 2026-10-25 on movie 27205 and TV 1399 S1E1.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'stream_scraper.dart';

const String vidzeeUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

class VidzeeScraper implements StreamScraper {
  VidzeeScraper({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 4),
              receiveTimeout: const Duration(seconds: 6),
              validateStatus: (_) => true,
              headers: const {
                'User-Agent': vidzeeUserAgent,
                'Referer': 'https://player.vidzee.wtf/',
                'Origin': 'https://player.vidzee.wtf',
                'Accept': 'application/json',
              },
            ));

  final Dio _dio;

  static const String apiBase = 'https://core.vidzee.wtf';
  static const String vidzeePlayerOrigin = 'https://player.vidzee.wtf';

  /// All services the API accepts. `v6:Hindi` / `3AHindi` are Hindi dubs;
  /// everything else answers `400 {"error":"Unknown server"}`.
  static const List<String> servers = [
    'dcloud',
    'ipcloud',
    'tik',
    'v6:Hindi',
    '3AHindi',
  ];

  @override
  String get id => 'vidzee';

  @override
  String get label => 'VidZee';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final path = request.isTv
        ? '/streams/tv/${request.tmdbId}/${request.season ?? 1}/${request.episode ?? 1}'
        : '/streams/movie/${request.tmdbId}';
    final results = await Future.wait(
      servers.map((s) => _one(path, s).catchError((Object e) {
            log('vidzee/$s: $e');
            return null;
          })),
    );
    return [for (final s in results) if (s != null) s];
  }

  Future<ScrapedSource?> _one(String path, String service) async {
    try {
      final res = await _dio.get<String>(
        '$apiBase$path?s=${Uri.encodeQueryComponent(service)}&e=0',
      );
      if (res.statusCode != 200) {
        log('vidzee/$service: HTTP ${res.statusCode} for $path');
        return null;
      }
      final body = res.data;
      final source = vidzeeSourceFrom(
        body is String ? _tryJson(body) : body,
        service: service,
      );
      if (source == null) {
        log('vidzee/$service: no stream in response for $path');
        return null;
      }
      return source;
    } catch (e) {
      log('vidzee/$service: $e');
      return null;
    }
  }

  static Object? _tryJson(String body) {
    try {
      return jsonDecode(body);
    } catch (_) {
      return null;
    }
  }
}

/// Parse the `{"language","url","headers"}` answer.
///
/// Returns null for anything that is not an absolute URL, so a changed payload
/// degrades to "no source" instead of handing the player a garbage string.
ScrapedSource? vidzeeSourceFrom(Object? json, {String service = 'dcloud'}) {
  if (json is! Map) return null;
  final url = json['url']?.toString().trim() ?? '';
  if (!url.startsWith('http')) return null;
  final language = json['language']?.toString().trim() ?? '';
  final extra = <String, String>{};
  final rawHeaders = json['headers'];
  if (rawHeaders is Map) {
    rawHeaders.forEach((k, v) {
      final key = k.toString();
      final value = v?.toString() ?? '';
      if (key.isNotEmpty && value.isNotEmpty) extra[key] = value;
    });
  }
  // The CDN rejects a request without the player origin, whatever the payload
  // says, so these come last and win.
  final headers = <String, String>{
    'User-Agent': vidzeeUserAgent,
    ...extra,
    'Referer': 'https://player.vidzee.wtf/',
    'Origin': 'https://player.vidzee.wtf',
  };
  final serviceName = service.contains(':') ? service.split(':').last : service;
  final label = language.isEmpty || language.toLowerCase() == 'auto'
      ? 'HLS · $serviceName'
      : 'HLS · $language';
  return ScrapedSource(
    provider: 'VidZee',
    title: label,
    url: url,
    headers: headers,
  );
}
