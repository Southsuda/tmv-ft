/// Cinemaos - cinemaos.in relay scrapers (MovieBoxMP4 `mb2`, Rive `z2`, Cinejoy
/// `s3`, Cinemaos-Moviebox `cx`, NetMovie `ntm`, Hexa `hx`, Lumen `lm`, Cinetaro
/// `vf`, VidnestFun `vn`, Multimovies `q4`, ...). A per-page `scrapeToken`, a
/// double-HMAC `secret`, and an AES-256-GCM / PBKDF2 answer; keys are bundled
/// client-side by upstream (not server secrets). Media URLs are plain signed
/// HTTPS - no P2P, no infoHash. Behavioral reimplementation, not a copy.
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class CinemaosScraper implements StreamScraper {
  CinemaosScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _base = 'https://cinemaos.in';

  // Client-bundled key material (served to every visitor in upstream's JS, not a server secret).
  static const _primaryKey =
      'a7f3b9c2e8d4f1a6b5c9e2d7f4a8b3c6e1d9f7a4b2c8e5d3f9a6b4c1e7d2f8a5';
  static const _secondaryKey =
      'd3f8a5b2c9e6d1f7a4b8c5e2d9f3a6b1c7e4d8f2a9b5c3e7d4f1a8b6c2e9d5f3';
  static const _encryptionKey =
      'a1b2c3d4e4f6477658455678901477567890abcdef1234567890abcdef123456';

  static const _reqHeaders = <String, String>{
    'User-Agent': kScraperUserAgent,
    'Referer': '$_base/',
  };

  /// Which upstream relay scrapers to ask (each falls back to [] on failure).
  static const _scraperIds = [
    'mb2',
    'z2',
    's3',
    'cx',
    'ntm',
    'hx',
    'lm',
    'vf',
    'vn',
    'q4',
  ];

  static const _sharedHeaders = <String, String>{
    'User-Agent': kScraperUserAgent,
  };

  @override
  String get id => 'cinemaos';

  @override
  String get label => 'Cinemaos';

  @override
  bool get needsImdb => false;

  // ---------- crypto ----------

  static String _hmacSha256Hex(String key, String data) {
    final h = crypto.Hmac(crypto.sha256, utf8.encode(key));
    return h.convert(utf8.encode(data)).toString();
  }

  /// secret = HMAC(secondary, HMAC(primary, content)); content = pipe-joined ids.
  static String contentHash({
    String? tmdbId,
    String? imdbId,
    String? seasonId,
    String? episodeId,
  }) {
    final parts = <String>[
      if (tmdbId != null && tmdbId.isNotEmpty) 'tmdbId:$tmdbId',
      if (imdbId != null && imdbId.isNotEmpty) 'imdbId:$imdbId',
      if (seasonId != null && seasonId.isNotEmpty) 'seasonId:$seasonId',
      if (episodeId != null && episodeId.isNotEmpty) 'episodeId:$episodeId',
    ];
    final content = parts.join('|');
    if (content.isEmpty) throw StateError('No valid content info provided');
    return _hmacSha256Hex(_secondaryKey, _hmacSha256Hex(_primaryKey, content));
  }

  static Uint8List _hexToBytes(String hex) {
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  /// [decryptPayload] off the UI isolate: PBKDF2 with 100k iterations costs
  /// a few hundred ms of pure Dart per server — times seven servers inside
  /// one scrape that is a multi-second main-isolate stall (ANR territory).
  static Future<Map<String, dynamic>> decryptPayloadAsync(
    Map<String, dynamic> d,
  ) => Isolate.run(() => decryptPayload(d));

  /// AES-256-GCM, key = PBKDF2-SHA256(ENCRYPTION_KEY, salt, 100k, 32),
  /// iv = `cin`, tag = `mao` appended to `encrypted` (server ships tag in `mao`;
  /// Node's `encrypted+mao` layout).
  static Map<String, dynamic> decryptPayload(Map<String, dynamic> d) {
    final salt = _hexToBytes((d['salt'] ?? '').toString());
    final iv = _hexToBytes((d['cin'] ?? '').toString());
    final encrypted = _hexToBytes((d['encrypted'] ?? '').toString());
    final tag = _hexToBytes((d['mao'] ?? '').toString());

    final pbkdf2 = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(salt, 100000, 32));
    final key = pbkdf2.process(Uint8List.fromList(utf8.encode(_encryptionKey)));

    final cipher = GCMBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));
    final input = Uint8List(encrypted.length + tag.length)
      ..setRange(0, encrypted.length, encrypted)
      ..setRange(encrypted.length, encrypted.length + tag.length, tag);
    final plain = cipher.process(input);
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) throw const FormatException('bad decrypt');
    return decoded.cast<String, dynamic>();
  }

  // ---------- source mapping ----------

  /// Normalize a quality word into the app's label shape ('4K', '1080p', ...).
  static String labelOf(String q) {
    final s = q.toLowerCase();
    if (s.contains('4k') || s.contains('2160')) return '4K';
    for (final n in ['1440', '1080', '720', '480', '360']) {
      if (s.contains(n)) return '${n}p';
    }
    return '';
  }

  static String qualityLabel(String? q, String? fallbackName) {
    final l = labelOf(q ?? '');
    if (l.isNotEmpty) return l;
    final f = labelOf(fallbackName ?? '');
    if (f.isNotEmpty) return f;
    if (q != null && q.isNotEmpty) return q;
    return 'Auto';
  }

  /// Map upstream type to our type name (diagnostic; transport auto-detects).
  static String mapType(String? t, String url) {
    final s = (t ?? '').toLowerCase();
    if (s == 'hls' || s == 'm3u8' || s == 'm3u') return 'hls';
    if (s == 'dash' || s == 'mpd') return 'dash';
    if (s == 'mp4') return 'mp4';
    if (s == 'mkv') return 'mkv';
    if (s == 'file') return 'file';
    if (url.contains('.m3u8')) return 'hls';
    if (url.contains('.mpd')) return 'dash';
    if (url.contains('.mkv')) return 'mkv';
    return 'mp4';
  }

  static Map<String, String> _playbackHeaders(dynamic v) {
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

  /// A source's word for a link's language, tidied. Null when it says nothing useful.
  static String? _audioOf(dynamic v) {
    if (v is! String) return null;
    final s = v.trim();
    final low = s.toLowerCase();
    if (s.isEmpty ||
        [
          'null',
          'unknown',
          'default',
          'auto',
          'shared',
          'multi',
        ].contains(low)) {
      return null;
    }
    return s;
  }

  // ---------- relay ----------

  Future<List<ScrapedSource>> _scrapeRelay(
    Map<String, String> paramsBase,
    String scraper,
    String referer,
    String secret,
    String token,
  ) async {
    final params = <String, String>{
      for (final e in paramsBase.entries)
        if (e.value.isNotEmpty) e.key: e.value,
      'secret': secret,
      '_st': token,
      'scraper': scraper,
    };
    final uri = Uri.parse('$_base/api/relay/scrape')
        .replace(queryParameters: params);
    final res = await _dio
        .get<String>(
          uri.toString(),
          options: Options(
            responseType: ResponseType.plain,
            headers: {..._reqHeaders, 'Referer': referer},
          ),
        )
        .timeout(const Duration(seconds: 12));
    if (res.statusCode != null && res.statusCode! >= 300) return const [];
    final body = res.data ?? '';
    if (body.isEmpty) return const [];
    final decoded = jsonDecode(body);
    if (decoded is! Map) return const [];
    final env = decoded.cast<String, dynamic>();
    final encRaw = env['data'];
    final enc = encRaw is Map ? encRaw.cast<String, dynamic>() : env;
    if (enc['encrypted'] == null ||
        enc['cin'] == null ||
        enc['mao'] == null ||
        enc['salt'] == null) {
      return const [];
    }
    if (enc['encrypted'].toString().isEmpty ||
        enc['cin'].toString().isEmpty ||
        enc['mao'].toString().isEmpty ||
        enc['salt'].toString().isEmpty) {
      return const [];
    }

    final scrape = await decryptPayloadAsync(enc);
    final sourcesRaw = scrape['sources'];
    final sources = sourcesRaw is Map ? sourcesRaw : const {};
    final out = <ScrapedSource>[];

    for (final e in sources.entries) {
      final key = '${e.key}';
      final srcRaw = e.value;
      if (srcRaw is! Map) continue;
      final src = srcRaw.cast<String, dynamic>();
      final url = src['url'];
      if (url is! String || !url.startsWith('http')) continue;
      final serverRaw = src['server'];
      final server = (serverRaw is String && serverRaw.isNotEmpty)
          ? serverRaw
          : key;
      final headers = {..._sharedHeaders, ..._playbackHeaders(src['headers'])};
      final audio = _audioOf(src['language']);
      final provider = audio == null
          ? 'Cinemaos · $server'
          : 'Cinemaos · $server ($audio)';
      out.add(
        ScrapedSource(
          provider: provider,
          title: qualityLabel(src['quality']?.toString(), key),
          url: url,
          headers: headers,
        ),
      );

      // extra multi-bitrate rungs shipped alongside the top variant
      final qualities = src['qualities'];
      if (qualities is Map) {
        for (final qe in qualities.entries) {
          final qn = '${qe.key}';
          final variantRaw = qe.value;
          if (variantRaw is! Map) continue;
          final variant = variantRaw.cast<String, dynamic>();
          final vurl = variant['url'];
          if (vurl is! String || !vurl.startsWith('http')) continue;
          if (vurl == url) continue;
          final qname = labelOf(qn).isNotEmpty ? labelOf(qn) : qn;
          out.add(
            ScrapedSource(
              provider: provider,
              title: qualityLabel(qname, key),
              url: vurl,
              headers: headers,
            ),
          );
        }
      }
    }
    return out;
  }

  // ---------- main ----------

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final kind = request.isTv ? 'tv' : 'movie';
      final isTv = request.isTv;
      final tmdbId = '${request.tmdbId}';
      String? imdbId = request.imdbId?.trim();
      if (imdbId == null || imdbId.isEmpty) imdbId = null;
      var title = (request.title?.trim().isNotEmpty ?? false)
          ? request.title!.trim()
          : 'Media';
      String? year = (request.year?.trim().isNotEmpty ?? false)
          ? request.year!.trim()
          : null;

      // Backfill title/year from the shared metadata mirror when the caller has none.
      if (title == 'Media' || year == null) {
        final meta = await fetchDbMeta(_dio, request.tmdbId, isTv);
        if (title == 'Media' && meta.title.isNotEmpty) title = meta.title;
        year ??= meta.year.isNotEmpty ? meta.year : null;
      }

      final seasonId = isTv ? '${request.season ?? 1}' : null;
      final episodeId = isTv ? '${request.episode ?? 1}' : null;

      // per-page token minted by upstream's SSR
      final watchUrl = '$_base/watch/$kind/$tmdbId';
      String html;
      try {
        final res = await _dio
            .get<String>(
              watchUrl,
              options: Options(
                responseType: ResponseType.plain,
                headers: _reqHeaders,
              ),
            )
            .timeout(const Duration(seconds: 12));
        html = res.data ?? '';
      } catch (_) {
        return const [];
      }
      if (html.isEmpty) return const [];
      final ti = html.indexOf('scrapeToken');
      if (ti < 0) return const [];
      final sliceEnd = (ti + 300).clamp(0, html.length);
      final tokenMatch = RegExp(r'(\d{10}\.[0-9a-f]{64})')
          .firstMatch(html.substring(ti, sliceEnd));
      if (tokenMatch == null) return const [];
      final token = tokenMatch.group(1)!;

      final secret = contentHash(
        tmdbId: tmdbId,
        imdbId: imdbId,
        seasonId: seasonId,
        episodeId: episodeId,
      );

      final paramsBase = <String, String>{'type': kind, 'tmdbId': tmdbId};
      if (imdbId != null) paramsBase['imdbId'] = imdbId;
      paramsBase['t'] = title;
      if (year != null && year.isNotEmpty) paramsBase['ry'] = year;
      if (isTv) {
        paramsBase['seasonId'] = seasonId!;
        paramsBase['episodeId'] = episodeId!;
      }

      final lists = await Future.wait(
        _scraperIds.map(
          (s) => _scrapeRelay(
            paramsBase,
            s,
            watchUrl,
            secret,
            token,
          ).catchError((Object _) => const <ScrapedSource>[]),
        ),
      );

      final seen = <String>{};
      final out = <ScrapedSource>[];
      for (final list in lists) {
        for (final f in list) {
          if (seen.contains(f.url)) continue;
          seen.add(f.url);
          out.add(f);
        }
      }
      // English streams first (then neutral, then dubs); callers re-rank on
      // quality, but emit English first anyway for cap-style consumers.
      out.sort((a, b) {
        final aEng = ScraperRegistry.englishRankOf(
          '${a.provider} ${a.title}',
          a.url,
        );
        final bEng = ScraperRegistry.englishRankOf(
          '${b.provider} ${b.title}',
          b.url,
        );
        return aEng.compareTo(bEng);
      });
      return out;
    } catch (e) {
      log('scraper cinemaos: $e');
      return const [];
    }
  }
}
