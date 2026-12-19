/// Cinejoy — cinejoy.pk's own API at api.wing.st, questions sealed by
/// enc-dec.app and answers opened again (behavioral reimplementation of the
/// embed-server port, not a copy).
///
/// Every server that has the title answers with a master playlist, handed over
/// whole. Their pieces are fragmented MP4 named as pictures (.png/.jpg) —
/// plain passthrough works for those; Polaris's pieces are MPEG-TS hidden
/// inside a real PNG, which the embed server's relay unwraps. Direct playback
/// of Polaris may therefore fail here; the other servers play as-is.
///
/// Flow per server: `GET enc-dec.app/api/enc-cinejoy?url=<wing url>` →
/// `POST api.wing.st/g` with the sealed bytes → `POST
/// enc-dec.app/api/dec-cinejoy {text,state}` → `result.data.stream[].playlist`.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

class CinejoyScraper implements StreamScraper {
  CinejoyScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _wing = 'https://api.wing.st';
  static const _encDec = 'https://enc-dec.app/api';

  /// Desktop Chrome UA, matching the embed server's sdkUA + wing expectations.
  static const _ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36';

  static const _cjHeaders = <String, String>{
    'User-Agent': _ua,
    'Referer': 'https://cinejoy.pk/',
    'Origin': 'https://cinejoy.pk',
  };

  static const _knownServers = [
    'light',
    'lisbon',
    'nebula',
    'sirius',
    'polaris',
  ];

  @override
  String get id => 'cinejoy';

  @override
  String get label => 'Cinejoy';

  @override
  bool get needsImdb => false;

  Future<List<({String name, bool uhd})>> _servers() async {
    const fallback = <({String name, bool uhd})>[
      (name: 'Light', uhd: true),
      (name: 'Lisbon', uhd: true),
      (name: 'Nebula', uhd: false),
    ];
    try {
      final listed = await fetchDynamic(
        _dio,
        '$_wing/servers',
        headers: {..._cjHeaders, 'Accept': '*/*'},
        timeout: const Duration(seconds: 3),
      );
      final list = dig(listed, ['servers']);
      if (list is List) {
        final known = <({String name, bool uhd})>[];
        for (final s in list) {
          if (s is! Map) continue;
          final name = '${s['name'] ?? ''}'.toLowerCase();
          if (_knownServers.contains(name)) {
            known.add((name: '${s['name']}', uhd: s['4k'] == true));
          }
        }
        if (known.isNotEmpty) return known;
      }
    } catch (_) {
      // keep the defaults
    }
    return fallback;
  }

  /// Best rendition of a master playlist as our label shape; `Auto`/`4K`
  /// from the server flag when the playlist states no resolution.
  static String qualityFromPlaylist(String master, {required bool uhd}) {
    var best = 0;
    var bestW = 0;
    for (final m in RegExp(
      r'RESOLUTION=(\d+)x(\d+)',
      caseSensitive: false,
    ).allMatches(master)) {
      final w = int.tryParse(m.group(1) ?? '') ?? 0;
      final h = int.tryParse(m.group(2) ?? '') ?? 0;
      if (h > best) {
        best = h;
        bestW = w;
      }
    }
    if (best == 0) return uhd ? '4K' : 'Auto';
    if (bestW >= 3800 || best >= 2160) return '4K';
    if (best >= 1440) return '1440p';
    if (best >= 1080) return '1080p';
    if (best >= 720) return '720p';
    return '${best}p';
  }

  static String base64UrlEncode(Uint8List bytes) =>
      base64Encode(bytes)
          .replaceAll('+', '-')
          .replaceAll('/', '_')
          .replaceAll('=', '');

  Future<List<ScrapedSource>> _server(
    ScrapeRequest request, {
    required String title,
    required String? year,
    required String server,
    required bool uhd,
  }) async {
    try {
      final params = <String, String>{
        'title': title,
        'type': request.isTv ? 'series' : 'movie',
        'year': year ?? '',
        'imdb': request.imdbId ?? '',
        'tmdb': '${request.tmdbId}',
        'server': server,
        if (request.isTv) ...{
          'season': '${request.season ?? 1}',
          'episode': '${request.episode ?? 1}',
        },
      };
      final query = params.entries
          .map(
            (e) =>
                '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}',
          )
          .join('&');
      final wingUrl = '$_wing/?$query';

      // 1) Seal the question.
      final enc = await fetchDynamic(
        _dio,
        '$_encDec/enc-cinejoy?url=${Uri.encodeComponent(wingUrl)}',
        headers: const {'User-Agent': _ua, 'Accept': 'application/json'},
        timeout: const Duration(seconds: 4),
      );
      final data = dig(enc, ['result', 'data']);
      final state = dig(enc, ['result', 'state']);
      if (data is! String || data.isEmpty || !truthy(state)) return const [];

      // 2) POST the sealed bytes to wing.st /g (raw response bytes). The
      // 5 s budget sufficed on desktop timings but the phone network
      // routinely needs longer for this host (observed >5 s timeouts).
      final sealed = await _dio
          .post<List<int>>(
            '$_wing/g',
            data: decodeB64(data),
            options: Options(
              responseType: ResponseType.bytes,
              headers: {..._cjHeaders, 'Accept': '*/*'},
              receiveTimeout: const Duration(seconds: 12),
            ),
          )
          .timeout(const Duration(seconds: 12));
      final sealedBytes = sealed.data;
      if (sealed.statusCode == null ||
          sealed.statusCode! < 200 ||
          sealed.statusCode! >= 300 ||
          sealedBytes == null ||
          sealedBytes.isEmpty) {
        return const [];
      }

      // 3) Open the answer. dec-cinejoy is fast from a desktop (~300 ms)
      // but routinely exceeds the 8 s default from a phone network, which
      // silently dropped Cinejoy from every source list on-device.
      final dec = await decCall(_dio, 'cinejoy', {
        'text': base64UrlEncode(Uint8List.fromList(sealedBytes)),
        'state': state,
      }, timeout: const Duration(seconds: 20));
      final items = dig(dec, ['result', 'data', 'stream']);
      if (items is! List) return const [];

      final out = <ScrapedSource>[];
      for (final item in items) {
        if (item is! Map) continue;
        final playlist = item['playlist'];
        if (playlist is! String || !playlist.startsWith('http')) continue;

        // The playlist answers, and its best quality is the link's label.
        final text = await fetchText(
          _dio,
          playlist,
          headers: _cjHeaders,
          timeout: const Duration(seconds: 6),
        );
        if (text == null || !text.contains('#EXTM3U')) continue;

        var quality = qualityFromPlaylist(text, uhd: uhd);
        if (quality == 'Auto' || (quality == '4K' && uhd == false)) {
          // One quality, no master (Polaris): its playlist is named after it.
          final m = RegExp(r'(\d{3,4})p\.m3u8')
              .firstMatch(Uri.parse(playlist).path);
          final h = int.tryParse(m?.group(1) ?? '');
          if (h != null && h > 0) {
            quality = h >= 2160 ? '4K' : '${h}p';
          }
        }

        out.add(
          ScrapedSource(
            provider: 'Cinejoy $server',
            title: quality,
            url: playlist,
            headers: _cjHeaders,
          ),
        );
      }
      return out;
    } catch (e) {
      log('scraper cinejoy/$server: $e');
      return const [];
    }
  }

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      var title = (request.title?.trim().isNotEmpty ?? false)
          ? request.title!.trim()
          : 'Media';
      var year = request.year?.trim();
      if (title == 'Media' || year == null || year.isEmpty) {
        final meta = await fetchDbMeta(_dio, request.tmdbId, request.isTv);
        if (title == 'Media' && meta.title.isNotEmpty) title = meta.title;
        if ((year == null || year.isEmpty) && meta.year.isNotEmpty) {
          year = meta.year;
        }
      }

      final servers = await _servers();
      final lists = await Future.wait(
        servers.map(
          (s) =>
              _server(
                request,
                title: title,
                year: year,
                server: s.name,
                uhd: s.uhd,
              ).timeout(
                // The whole seal→POST→open→inspect chain; individual steps
                // legitimately take 10-20 s from a phone network. The
                // registry/deep-sweep budgets still gate the total.
                const Duration(seconds: 40),
                onTimeout: () => const <ScrapedSource>[],
              ),
        ),
      );

      final seen = <String>{};
      final out = <ScrapedSource>[];
      for (final list in lists) {
        for (final f in list) {
          if (seen.add(f.url)) out.add(f);
        }
      }
      return out;
    } catch (e) {
      log('scraper cinejoy: $e');
      return const [];
    }
  }
}
