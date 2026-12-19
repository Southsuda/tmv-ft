/// CinemaArmy — per-server 302 redirects carrying XOR-encrypted URLs.
///
/// ```text
/// GET https://cinema.army/watch?id={tmdb}&type=movie  (or &type=tv…)
///     headers: X-Stream-Token: HMAC_SHA256("<tmdb>:<minute>")  (Origin: the site)
///     → 302 Location: …/<hex-xor-ciphertext>
/// ```
///
/// The ciphertext decrypts with a repeating hex key; the minute in the token
/// is UTC. Redirects are NOT followed — the Location header is the answer.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class CinemaarmyScraper implements StreamScraper {
  CinemaarmyScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://cinema.army';

  static const _servers = [
    ('cookiebakers', 'CookieBakers'),
    ('tcloud', 'TCloud'),
    ('ipcloud', 'IPCloud'),
    ('dcloud', 'DCloud'),
    ('tidb', 'TIDB'),
  ];

  @override
  String get id => 'cinemaarmy';

  @override
  String get label => 'CinemaArmy';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final minute = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 60000;
      final token = buildCinemaToken('${request.tmdbId}', minute);
      final base = request.isTv
          ? '$_base/watch?id=${request.tmdbId}&type=tv'
              '&season=${request.season ?? 1}&episode=${request.episode ?? 1}'
          : '$_base/watch?id=${request.tmdbId}&type=movie';
      final results = await Future.wait([
        for (final s in _servers)
          _dio
              .get<String>(
                '$base&server=${s.$1}',
                options: Options(
                  headers: {
                    'User-Agent': kScraperUserAgent,
                    'Accept': 'application/json',
                    'Referer': base,
                    'Origin': _base,
                    'X-Stream-Token': token,
                  },
                  // The redirect IS the answer; following it loses the URL.
                  followRedirects: false,
                  validateStatus: (_) => true,
                  responseType: ResponseType.plain,
                ),
              )
              .timeout(const Duration(seconds: 10))
              .then((res) {
                final loc = res.headers.value('location');
                if (res.statusCode != 302 || loc == null || loc.isEmpty) {
                  return null;
                }
                final url = cinemaDecryptUrl(loc);
                if (!url.startsWith('http')) return null;
                return ScrapedSource(
                  provider: 'CinemaArmy · ${s.$2}',
                  title: 'Auto',
                  url: url,
                  headers: {
                    'User-Agent': kScraperUserAgent,
                    'Referer': '$_base/',
                    'Origin': _base,
                  },
                );
              })
              .catchError((Object _) => null),
      ]);
      return [
        for (final s in results)
          if (s != null) s,
      ];
    } catch (e) {
      log('scraper cinemaarmy: $e');
      return const [];
    }
  }
}

/// `HMAC_SHA256("<tmdbId>:<utcMinute>")` as lowercase hex.
String buildCinemaToken(String tmdbId, int minute) => crypto.Hmac(
      crypto.sha256,
      utf8.encode(cinemaHmacKey),
    ).convert(utf8.encode('$tmdbId:$minute')).toString();

/// Static service key for the HMAC and the XOR stream.
const String cinemaHmacKey =
    'a2cfc9eaa2a3690b5d4f6b5f958dbdeae52a097283d375bd253e7c7062524f5';

/// Static XOR key (hex) for the redirect ciphertext.
const String cinemaXorKey =
    'f16a6b92fcd6eed3e9476297f893f2505c32f79bc6efef9b6c95496aa5914548';

/// Decrypt a redirect Location: already-a-URL passes through, else hex → XOR
/// with the repeating key → the stream URL.
String cinemaDecryptUrl(String enc) {
  if (enc.startsWith('http://') || enc.startsWith('https://')) return enc;
  try {
    final data = decodeB64(enc.replaceAll(RegExp(r'\s+'), ''));
    final keyBytes = [
      for (var i = 0; i < cinemaXorKey.length; i += 2)
        int.parse(cinemaXorKey.substring(i, i + 2), radix: 16),
    ];
    final plain = [
      for (var i = 0; i < data.length; i++)
        data[i] ^ keyBytes[i % keyBytes.length],
    ];
    final url = utf8.decode(plain, allowMalformed: true).trim();
    return url.startsWith('http') ? url : '';
  } catch (_) {
    return '';
  }
}
