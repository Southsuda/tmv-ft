/// Hexa (`hexa.su`) — extracted to direct HLS, no browser.
///
/// Hexa wraps every answer in a per-request cipher, but it does not implement
/// the cipher in its own client: it asks a public service (`enc-dec.app`, repo
/// `smy778/EncDecEndpoints`) to encrypt the request headers and decrypt the
/// body. That service is reachable from anywhere, which is what makes this
/// extractable:
///
/// ```text
/// POST https://cap.hexa.su/15d2cf0395/challenge  {} → challenge document
/// POST https://enc-dec.app/api/enc-hexa  {"challenge_data": <doc>}
///      → {"status":200,"result":{…solved…}}
/// POST https://cap.hexa.su/15d2cf0395/redeem  <solved>
///      → {"token":…}            (reused for 18 titles)
/// GET  https://theemoviedb.hexa.su/api/tmdb/movie/{tmdb}/images
///      headers: Referer https://hexa.su/
///               X-Fingerprint-Lite e9136c41504646444
///               X-Api-Key            <32 random bytes, hex>
///               X-Cap-Token          <token>
///      → ciphertext
/// POST https://enc-dec.app/api/dec-hexa  {"text":<ciphertext>,"key":<same key>}
///      → {"status":200,"result":{"sources":[{"server":"alpha","url":"…m3u8"}, …]}}
/// ```
///
/// TV swaps the path for
/// `/api/tmdb/tv/{tmdb}/season/{s}/episode/{e}/images`.
///
/// Verified live 2026-10-25 on movie 27205: four servers, the `alpha` one is a
/// plain m3u8 (`200 application/x-mpegurl`) whose segments are MPEG-TS
/// (`206 video/mp2t`, sync byte `0x47`). The CDN needs no Referer — a bare UA is
/// enough — so no headers are attached to playback. NOTE 2026-11-16: plain
/// `GET /api/enc-hexa` now answers 400 ("Expected body: challenge_data"), so
/// the token comes from the cap challenge flow, not the old GET.
library;

import 'dart:convert';
import 'dart:math';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

const String hexaUserAgent =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.36';

class HexaScraper implements StreamScraper {
  HexaScraper({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 6),
              receiveTimeout: const Duration(seconds: 10),
              validateStatus: (_) => true,
              // The cipher service rate-limits by client: Dart's default
              // `Dart/3.x (dart:io)` agent is answered `500 oop! too many
              // requests` while a browser UA is served normally.
              headers: const {'User-Agent': hexaUserAgent},
            ));

  final Dio _dio;

  static const String cipherApi = 'https://enc-dec.app/api';
  static const String mediaApi = 'https://theemoviedb.hexa.su/api/tmdb';

  /// Static client fingerprint Hexa's page sends with every request.
  static const String fingerprint = 'e9136c41504646444';

  @override
  String get id => 'hexa';

  @override
  String get label => 'Hexa';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final token = await _token();
      if (token.isEmpty) {
        log('hexa: no cap token');
        return const [];
      }
      final key = _randomKey();
      final path = request.isTv
          ? '/tv/${request.tmdbId}/season/${request.season ?? 1}'
              '/episode/${request.episode ?? 1}/images'
          : '/movie/${request.tmdbId}/images';
      final enc = await _dio.get<String>(
        '$mediaApi$path',
        options: Options(
          responseType: ResponseType.plain,
          headers: {
            'User-Agent': hexaUserAgent,
            'Referer': 'https://hexa.su/',
            'Accept': 'text/plain',
            'X-Fingerprint-Lite': fingerprint,
            'X-Api-Key': key,
            'X-Cap-Token': token,
          },
        ),
      );
      final cipher = enc.data ?? '';
      if (enc.statusCode != 200 || cipher.isEmpty) {
        // A solved token the media host rejects is spent — drop it so the
        // next title solves a fresh one instead of retrying a dead token.
        _cachedToken = '';
        _tokenUses = 0;
        log('hexa: images HTTP ${enc.statusCode}');
        return const [];
      }
      final plain = await _decrypt(cipher, key);
      if (plain == null) return const [];
      final out = hexaSourcesFrom(plain);
      if (out.isEmpty) log('hexa: decrypted payload had no m3u8');
      return out;
    } catch (e) {
      log('hexa: $e');
      return const [];
    }
  }

  /// `enc-dec.app` issues the token from a cap challenge, and the token stays
  /// valid for a bounded number of titles — it is solved once, then reused.
  static String _cachedToken = '';
  static int _tokenUses = 0;

  /// Titles served per solved token before the cap must be solved again.
  static const int _tokenReuseLimit = 18;

  static const _capBase = 'https://cap.hexa.su/15d2cf0395';

  static const _challengeHeaders = {
    'Content-Type': 'application/json',
    'Accept': 'application/json',
    'Accept-Language': 'en-US,en;q=0.9',
    'Origin': 'https://hexa.su',
    'Referer': 'https://hexa.su/',
    'User-Agent': hexaUserAgent,
  };

  Future<String> _token() async {
    if (_cachedToken.isNotEmpty && _tokenUses < _tokenReuseLimit) {
      _tokenUses++;
      return _cachedToken;
    }
    _cachedToken = '';
    _tokenUses = 0;
    try {
      final challenge = await postJson(
        _dio,
        '$_capBase/challenge',
        body: {},
        headers: _challengeHeaders,
      );
      if (challenge == null) {
        log('hexa: cap challenge unanswered');
        return '';
      }
      final solved = await postJson(
        _dio,
        '$cipherApi/enc-hexa',
        body: {'challenge_data': challenge},
        headers: const {
          'Content-Type': 'application/json',
          'User-Agent': hexaUserAgent,
        },
      );
      if (solved is! Map ||
          solved['status'] != 200 ||
          solved['result'] is! Map) {
        log('hexa: cap solve failed');
        return '';
      }
      final redeemed = await postJson(
        _dio,
        '$_capBase/redeem',
        body: (solved['result'] as Map).cast<String, dynamic>(),
        headers: _challengeHeaders,
      );
      final token =
          redeemed is Map ? redeemed['token']?.toString() ?? '' : '';
      if (token.isEmpty) {
        log('hexa: cap redeem empty');
        return '';
      }
      _cachedToken = token;
      _tokenUses = 1;
      return token;
    } catch (e) {
      log('hexa: cap token failed: $e');
      return '';
    }
  }

  Future<String?> _decrypt(String cipher, String key) async {
    final res = await _dio.post<dynamic>(
      '$cipherApi/dec-hexa',
      data: {'text': cipher, 'key': key},
      options: Options(contentType: 'application/json'),
    );
    final data = res.data;
    if (data is Map) {
      final result = data['result'];
      if (result is Map) return jsonEncode(result);
      if (result is String) return result;
    }
    log('hexa: decrypt failed (${res.statusCode})');
    return null;
  }

  /// 32 random bytes as hex — Hexa's key must be exactly that.
  String _randomKey() {
    final rnd = Random.secure();
    return List.generate(32, (_) => rnd.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }
}

/// Turn the decrypted `{"sources":[{"server","url"}]}` into playable rows.
///
/// Only HLS entries are kept: the proxy entries (`/proxy?data=…`) are a
/// different transport this client does not speak, and handing the player one
/// would just be a 0-byte failure.
List<ScrapedSource> hexaSourcesFrom(Object? decrypted) {
  Object? payload = decrypted;
  if (payload is String) {
    try {
      payload = jsonDecode(payload);
    } catch (_) {
      return const [];
    }
  }
  if (payload is! Map) return const [];
  final raw = payload['sources'];
  if (raw is! List) return const [];
  final out = <ScrapedSource>[];
  for (final entry in raw) {
    if (entry is! Map) continue;
    final url = entry['url']?.toString().trim() ?? '';
    if (!url.startsWith('http') || !url.contains('.m3u8')) continue;
    final server = entry['server']?.toString().trim() ?? '';
    out.add(ScrapedSource(
      provider: 'Hexa',
      title: server.isEmpty ? 'HLS' : 'HLS · $server',
      url: url,
    ));
  }
  return out;
}
