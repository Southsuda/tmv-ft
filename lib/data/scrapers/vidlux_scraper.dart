/// VidLux — AES-256-GCM payloads, one server at a time in priority order.
///
/// ```text
/// GET https://vidlux.xyz/embed/movie/{tmdb}/  (or /embed/tv/{tmdb}/{s}/{e})
///     → page carrying  <13 digits>.<8 hex>.<64 hex>  (or requestToken:…)
/// GET https://vidlux.xyz/api/extract/{server}?id=&type=[&season&episode]
///     &_t={token}
///     → {"encrypted":…,"data":"<base64 iv+ciphertext+tag>"} | {"streams":…}
/// ```
///
/// The GCM key is `SHA-256("vidlux-stream-encryption-2026-secure-key")`.
/// Servers are asked concurrently but the first server in priority order with
/// streams wins — order is the ranking, not speed.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class VidluxScraper implements StreamScraper {
  VidluxScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://vidlux.xyz';

  /// Passphrase the GCM key derives from (SHA-256).
  static const _passphrase = 'vidlux-stream-encryption-2026-secure-key';

  static const _playbackHeaders = {
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
    'Origin': _base,
  };

  static const _servers = [
    ('robot', 'Robot'),
    ('titan', 'Titan'),
    ('spider', 'Spider'),
    ('dragon', 'Dragon'),
    ('quasar', 'Quasar'),
    ('vidfast', 'Flux'),
    ('rocket', 'Aether'),
    ('star', 'Star'),
    ('bolt', 'Bolt'),
    ('quilox', 'Quilox'),
    ('vidrock', 'Nova'),
    ('dubai', 'Dubai'),
    ('magic', 'Magic'),
    ('vixsrc', 'Aura'),
    ('astra', 'Astra'),
  ];

  @override
  String get id => 'vidlux';

  @override
  String get label => 'VidLux';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final embedUrl = request.isTv
          ? '$_base/embed/tv/${request.tmdbId}/${request.season ?? 1}/'
              '${request.episode ?? 1}'
          : '$_base/embed/movie/${request.tmdbId}';
      final html = await fetchText(_dio, embedUrl, headers: {
        'User-Agent': kScraperUserAgent,
        'Referer': '$_base/',
      });
      final token = html == null ? '' : extractVidluxToken(html);
      if (token.isEmpty) return const [];
      final query = request.isTv
          ? 'id=${request.tmdbId}&type=tv&_t=$token'
              '&season=${request.season ?? 1}&episode=${request.episode ?? 1}'
          : 'id=${request.tmdbId}&type=movie&_t=$token';
      final headers = {
        'Accept': '*/*',
        'Accept-Language': 'en-US,en;q=0.9',
        'User-Agent': kScraperUserAgent,
        'Referer': embedUrl,
        'Origin': _base,
      };
      final results = await Future.wait([
        for (final s in _servers)
          getRaw(_dio, '$_base/api/extract/${s.$1}?$query',
                  headers: headers,
                  timeout: const Duration(seconds: 10))
              .then((res) => res == null || res.status >= 300
                  ? const <ScrapedSource>[]
                  : parseVidluxAnswer(res.body, server: s.$2))
              .catchError((Object _) => const <ScrapedSource>[]),
      ]);
      for (final list in results) {
        if (list.isNotEmpty) return list;
      }
      return const [];
    } catch (e) {
      log('scraper vidlux: $e');
      return const [];
    }
  }
}

/// The stage token out of the embed page: `<13 digits>.<8 hex>.<64 hex>`,
/// else a `requestToken`-shaped value.
String extractVidluxToken(String html) {
  final m = RegExp(r'(\d{13}\.[a-f0-9]{8}\.[a-f0-9]{64})',
          caseSensitive: false)
      .firstMatch(html);
  if (m != null) return m[1]!;
  return RegExp("requestToken[\"'\\s:]+([a-zA-Z0-9._-]+)",
          caseSensitive: false)
      .firstMatch(html)?[1] ??
      '';
}

/// Decrypt one `{"encrypted","data"}` envelope. Null when the envelope is
/// absent (plain answers pass through) or the tag fails.
dynamic vidluxDecrypt(dynamic data) {
  try {
    final encrypted = dig(data, ['encrypted']);
    final b64 = dig(data, ['data']);
    if (!truthy(encrypted) || b64 is! String) return data;
    final key = Uint8List.fromList(crypto.sha256
        .convert(utf8.encode(VidluxScraper._passphrase))
        .bytes);
    final raw = decodeB64(b64);
    if (raw.length < 12 + 16) return null;
    final gcm = GCMBlockCipher(AESEngine())
      ..init(
          false,
          AEADParameters(
              KeyParameter(key), 128, Uint8List.sublistView(raw, 0, 12),
              Uint8List(0)));
    final plain = utf8.decode(gcm.process(Uint8List.sublistView(raw, 12)));
    return jsonDecode(plain);
  } catch (_) {
    return null;
  }
}

/// Pure parser for one server answer: `streams`/`sources` rows, decrypted
/// when wrapped. Bare numbers gain their `p`.
List<ScrapedSource> parseVidluxAnswer(String body, {required String server}) {
  dynamic data;
  try {
    data = jsonDecode(body);
  } catch (_) {
    return const [];
  }
  data = vidluxDecrypt(data) ?? data;
  final streams = dig(data, ['streams']) is List
      ? dig(data, ['streams']) as List
      : (dig(data, ['sources']) is List
          ? dig(data, ['sources']) as List
          : const []);
  final out = <ScrapedSource>[];
  final seen = <String>{};
  for (final item in streams) {
    if (item is! Map) continue;
    var url = firstString(item.cast<String, dynamic>(), ['file', 'url']);
    if (url.isEmpty) continue;
    if (url.startsWith('/')) url = '${VidluxScraper._base}$url';
    if (!url.startsWith('http') || !seen.add(url)) continue;
    var quality = firstString(item.cast<String, dynamic>(), ['quality']);
    if (quality.isEmpty) quality = 'Auto';
    if (RegExp(r'^\d+$').hasMatch(quality.trim())) {
      quality = '${quality.trim()}p';
    }
    out.add(ScrapedSource(
      provider: 'VidLux · $server',
      title: quality,
      url: url,
      headers: VidluxScraper._playbackHeaders,
    ));
  }
  return out;
}
