/// Vidly — sealed blobs in the watch page, decrypted with a salted stream
/// cipher, plus a thumbnail-server fallback.
///
/// ```text
/// GET https://vidly.pro/movie/{tmdb}?preview=1
/// GET https://vidly.pro/tv/{tmdb}/{s}/{e}?preview=1
///     → page carrying  v1.<base64url:12-byte salt + cipher>
///     → {"provider":{"label":…},"streams":[{"url","quality","type",
///                                           "language"}]}
/// ```
///
/// Masters expand to one row per variant (resolution as quality); plain files
/// stay one row. When the page carries no sealed blob, a `/media/{id}/thumbs`
/// URL reveals the media host and its `index.m3u8` is probed the same way.
/// Tile/thumbnail/sprite URLs are never rows.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VidlyScraper implements StreamScraper {
  VidlyScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidly.pro';

  static const _headers = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
    'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
  };

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
  };

  @override
  String get id => 'vidly';

  @override
  String get label => 'Vidly';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final target = request.isTv
          ? '$_base/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}?preview=1'
          : '$_base/movie/${request.tmdbId}?preview=1';
      final html = await fetchText(_dio, target,
          headers: _headers, timeout: const Duration(seconds: 10));
      if (html == null || html.isEmpty) return const [];
      final out = <ScrapedSource>[];
      final seen = <String>{};
      void add(String url, String quality, String? label,
          String? language) {
        if (isVidlyJunkUrl(url) || !seen.add(url)) return;
        out.add(ScrapedSource(
          provider: 'Vidly · $label${language != null ? ' ($language)' : ''}',
          title: quality,
          url: url,
          headers: _playbackHeaders,
        ));
      }

      final sealed = extractVidlySealed(html);
      if (sealed != null) {
        final data = vidlyDecrypt(sealed);
        final streams = dig(data, ['streams']);
        if (streams is List) {
          final label = '${dig(data, ['provider', 'label']) ?? ''}';
          final providerLabel = label.isEmpty ? 'Vidly' : label;
          for (final stream in streams) {
            if (stream is! Map) continue;
            final url = dig(stream, ['url']);
            if (url is! String || !url.startsWith('http')) continue;
            final language = audioLabel(stream['language']);
            if (url.contains('.m3u8')) {
              for (final v in await _variants(url)) {
                if (isVidlyJunkUrl(v.url) || !seen.add(v.url)) continue;
                out.add(ScrapedSource(
                  provider: 'Vidly · $providerLabel (${v.quality})',
                  title: v.quality,
                  url: v.url,
                  headers: _playbackHeaders,
                ));
              }
              continue;
            }
            var quality = truthy(stream['quality'])
                ? '${stream['quality']}'.trim()
                : 'Auto';
            if (RegExp(r'^\d+$').hasMatch(quality)) quality = '${quality}p';
            add(url, quality, providerLabel,
                language != null ? '${stream['language']}' : null);
          }
        }
      }
      if (out.isEmpty) {
        final m = RegExp(
                "https?://[^\"'\\s<>]+/media/([a-zA-Z0-9_-]+)/thumbs",
                caseSensitive: false)
            .firstMatch(html);
        if (m != null) {
          final master = '${m[0]!.split('/media/').first}/media/${m[1]}/index.m3u8';
          for (final v in await _variants(master)) {
            if (isVidlyJunkUrl(v.url) || !seen.add(v.url)) continue;
            out.add(ScrapedSource(
              provider: 'Vidly · Direct (${v.quality})',
              title: v.quality,
              url: v.url,
              headers: _playbackHeaders,
            ));
          }
          if (out.isEmpty &&
              !isVidlyJunkUrl(master) &&
              seen.add(master)) {
            out.add(ScrapedSource(
              provider: 'Vidly · Direct',
              title: 'Auto',
              url: master,
              headers: _playbackHeaders,
            ));
          }
        }
      }
      out.sort((a, b) =>
          _qualityWeight(b.title) - _qualityWeight(a.title));
      return out;
    } catch (e) {
      log('scraper vidly: $e');
      return const [];
    }
  }

  Future<List<({String url, String quality})>> _variants(String master) async {
    try {
      final text = await fetchText(_dio, master,
          headers: _playbackHeaders,
          timeout: const Duration(seconds: 6));
      if (text == null ||
          !text.contains('#EXTM3U') ||
          !text.contains('#EXT-X-STREAM-INF')) {
        return const [];
      }
      final base = master.substring(0, master.lastIndexOf('/') + 1);
      final lines = text.split('\n').map((l) => l.trim()).toList();
      final out = <({String url, String quality})>[];
      for (var i = 0; i < lines.length; i++) {
        if (!lines[i].startsWith('#EXT-X-STREAM-INF')) continue;
        final m = RegExp(r'RESOLUTION=\d+x(\d+)', caseSensitive: false)
            .firstMatch(lines[i]);
        final next = i + 1 < lines.length ? lines[i + 1] : '';
        if (next.isEmpty || next.startsWith('#')) continue;
        out.add((
          url: next.startsWith('http') ? next : '$base$next',
          quality: m == null ? 'Auto' : '${m[1]}p'
        ));
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}

/// Tile/thumbnail/sprite URLs are artwork, never streams.
bool isVidlyJunkUrl(String url) =>
    url.isEmpty ||
    RegExp(r'tiles|thumbs?|sprite', caseSensitive: false).hasMatch(url);

/// The `v1.…` sealed blob in the watch page, if any.
String? extractVidlySealed(String html) =>
    RegExp(r'v1\.[a-zA-Z0-9_\-]{100,}').firstMatch(html)?[0];

/// 32-bit helpers for the salted stream cipher (same JS `|0` semantics as the
/// title-key cipher in the Rive scraper).
int _u32(int x) => x & 0xFFFFFFFF;
int _i32(int x) => ((x & 0xFFFFFFFF) ^ 0x80000000) - 0x80000000;

/// Decrypt a `v1.` blob: 12-byte salt, then a 4-lane keystream seeded from the
/// service secret and the salt. Returns the decoded JSON, or null.
dynamic vidlyDecrypt(String sealed) {
  if (!sealed.startsWith('v1.')) return null;
  try {
    const secret = r'vY7#qL2!mZ9@wK4$';
    final bytes = decodeB64(sealed
        .substring(3)
        .replaceAll('-', '+')
        .replaceAll('_', '/'));
    if (bytes.length <= 12) return null;
    final salt = bytes.sublist(0, 12);
    final c = Uint8List.fromList(bytes.sublist(12));
    final keys = <int>[];
    for (var s = 0; s < 4; s++) {
      var n = _u32(0x811c9dc5 ^ (0x9e3779b9 * s));
      for (final ch in secret.codeUnits) {
        n = _u32((n ^ ch) * 0x1000193);
      }
      for (final b in salt) {
        n = _u32((n ^ b) * 0x1000193);
      }
      keys.add(n);
    }
    var sKey = keys[0], nKey = keys[1], lKey = keys[2], aKey = keys[3];
    var r = 0;
    for (var i = 0; i < c.length; i++) {
      if ((3 & i) == 0) {
        lKey = _u32(lKey);
        aKey = _u32(aKey);
        sKey = _u32(sKey);
        nKey = _u32(nKey);
        var e = _i32(sKey + nKey);
        sKey = _i32(nKey ^ (nKey >> 9));
        nKey = _i32(lKey + _i32(lKey << 3));
        aKey = _i32(aKey + 1);
        e = _i32(e + aKey);
        lKey = _i32(_i32(_i32(lKey << 21) | (lKey >> 11)) + e);
        r = _u32(e);
      }
      c[i] ^= (r >> ((3 & i) * 8)) & 255;
    }
    return jsonDecode(utf8.decode(c, allowMalformed: true));
  } catch (_) {
    return null;
  }
}
int _qualityWeight(String quality) {
  final s = quality.toLowerCase();
  if (s.contains('4k') || s.contains('2160')) return 2160;
  final m = RegExp(r'\d+').firstMatch(s);
  return m == null ? 0 : int.parse(m[0]!);
}
