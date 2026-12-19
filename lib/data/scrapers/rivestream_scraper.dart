/// Rive (`rivestream.app`) — an aggregator, not a single site.
///
///   GET https://www.rivestream.app/api/backendfetch?requestID=VideoProviderServices&secretKey=rive
///       → {data: [<service names>]}
///   GET .../backendfetch?requestID=movieVideoProvider&id=<tmdb>&service=<name>&secretKey=<key>
///   GET .../backendfetch?requestID=tvVideoProvider&id=<tmdb>&season=&episode=&service=<name>&secretKey=<key>
///       → {"data": {"sources": [{"url","quality","source","format"}]}}
///
/// `secretKey` is a per-title hash (`riveSecretKey`), not a static token; the
/// arithmetic is reimplemented here from the documented algorithm, not copied.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

// ---------------------------------------------------------------------------
// Title-key algorithm (reimplemented).
//
// The gateway expects `secretKey` to be a keyed hash of the TMDB id: pick a
// pad string from a fixed table, splice it into the id, run two mixing
// passes, base64 the result. All arithmetic is 32-bit; the helpers below
// reproduce JS `| 0` / `>>> 0` semantics exactly.
// ---------------------------------------------------------------------------

int _i32(int x) => ((x & 0xFFFFFFFF) ^ 0x80000000) - 0x80000000;
int _u32(int x) => x & 0xFFFFFFFF;
int _shl(int a, int b) => _i32(_i32(a) << (b & 31));
int _ushr(int a, int b) => _u32(a) >> (b & 31);

String _hex8(int v) => (v < 0 ? '-${(-v).toRadixString(16)}' : v.toRadixString(16)).padLeft(8, '0');

String _mixInner(String s) {
  var t = 0;
  for (var n = 0; n < s.length; n++) {
    final r = s.codeUnitAt(n);
    t = _u32(r + _shl(t, 6) + _shl(t, 16) - t);
    final i = _u32(_shl(t, n % 5) | _ushr(t, 32 - (n % 5)));
    t = _i32(t ^ _u32(i ^ (_shl(r, n % 7) | _ushr(r, 8 - (n % 7)))));
    t = _u32(t + _i32(_ushr(t, 11) ^ _shl(t, 3)));
  }
  t = _i32(t ^ _ushr(t, 15));
  t = _u32((65535 & t) * 49842 + _shl((_ushr(t, 16) * 49842) & 65535, 16));
  t = _i32(t ^ _ushr(t, 13));
  t = _u32((65535 & t) * 40503 + _shl((_ushr(t, 16) * 40503) & 65535, 16));
  t = _i32(t ^ _ushr(t, 16));
  return _hex8(t);
}

String _mixOuter(String s) {
  var n = _i32(3735928559 ^ s.length);
  for (var e = 0; e < s.length; e++) {
    final r = s.codeUnitAt(e);
    final rXor = (_i32(131 * e + 89) ^ _shl(r, e % 5)) & 255;
    final r2 = r ^ rXor;
    n = _i32(_u32(_shl(n, 7) | _ushr(n, 25)) ^ r2);
    final idx = (65535 & n) * 60205;
    final o2 = _shl(_ushr(n, 16) * 60205, 16);
    n = _u32(idx + o2);
    n = _i32(n ^ _ushr(n, 11));
  }
  n = _i32(n ^ _ushr(n, 15));
  n = _u32((65535 & n) * 49842 + _shl(_ushr(n, 16) * 49842, 16));
  n = _i32(n ^ _ushr(n, 13));
  n = _u32((65535 & n) * 40503 + _shl(_ushr(n, 16) * 40503, 16));
  n = _i32(n ^ _ushr(n, 16));
  n = _u32((65535 & n) * 10196 + _shl(_ushr(n, 16) * 10196, 16));
  return _hex8(_i32(n ^ _ushr(n, 15)));
}

/// Pad table the gateway's JS uses (70 entries — the length is part of the
/// algorithm: `tmdb % 70` picks the pad).
const List<String> _padTable = [
  '4Z7lUo', 'gwIVSMD', 'PLmz2elE2v', 'Z4OFV0', 'SZ6RZq6Zc', 'zhJEFYxrz8',
  'FOm7b0', 'axHS3q4KDq', 'o9zuXQ', '4Aebt', 'wgjjWwKKx', 'rY4VIxqSN',
  'kfjbnSo', '2DyrFA1M', 'YUixDM9B', 'JQvgEj0', 'mcuFx6JIek', 'eoTKe26gL',
  'qaI9EVO1rB', '0xl33btZL', '1fszuAU', 'a7jnHzst6P', 'wQuJkX', 'cBNhTJlEOf',
  'KNcFWhDvgT', 'XipDGjST', 'PCZJlbHoyt', '2AYnMZkqd', 'HIpJh', 'KH0C3iztrG',
  'W81hjts92', 'rJhAT', 'NON7LKoMQ', 'NMdY3nsKzI', 't4En5v', 'Qq5cOQ9H',
  'Y9nwrp', 'VX5FYVfsf', 'cE5SJG', 'x1vj1', 'HegbLe', 'zJ3nmt4OA',
  'gt7rxW57dq', 'clIE9b', 'jyJ9g', 'B5jXjMCSx', 'cOzZBZTV', 'FTXGy',
  'Dfh1q1', 'ny9jqZ2POI', 'X2NnMn', 'MBtoyD', 'qz4Ilys7wB', '68lbOMye',
  '3YUJnmxp', '1fv5Imona', 'PlfvvXD7mA', 'ZarKfHCaPR', 'owORnX', 'dQP1YU',
  'dVdkx', 'qgiK0E', 'cx9wQ', '5F9bGa', '7UjkKrp', 'Yvhrj',
  'wYXez5Dg3', 'pG4GMU', 'MwMAu', 'rFRD5wlM',
];

/// Visible for tests: the gateway rejects a wrong key with an empty list.
String riveSecretKey(String? id) {
  if (id == null) return 'rive';
  try {
    final String pad;
    final int at;
    final asNum = num.tryParse(id);
    if (asNum == null) {
      final sum = id.codeUnits.fold<int>(0, (a, c) => a + c);
      pad = _padTable[sum % _padTable.length];
      at = (sum % id.length) ~/ 2;
    } else {
      final i = asNum.toInt();
      pad = _padTable[i % _padTable.length];
      at = (i % id.length) ~/ 2;
    }
    final mixed = _mixOuter(_mixInner(id.substring(0, at) + pad + id.substring(at)));
    return base64.encode(utf8.encode(mixed));
  } catch (_) {
    return 'topSecret';
  }
}

class RiveStreamScraper implements StreamScraper {
  RiveStreamScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  static const _gateway = 'https://www.rivestream.app/api/backendfetch';

  /// Fallback when the provider list itself is unreachable. Refreshed from the
  /// live list 2026-11-16 — the gateway rotates these names, so a stale
  /// fallback silently queries dead providers.
  static const List<String> _defaults = [
    'apogee',
    'borealis',
    'oberon',
    'electra',
    'fortress',
    'kismet',
    'rift',
    'valiant',
    'sentinel',
    'mirage',
    'prometheus',
    'lumen',
    'pulse',
    'primevids',
    'citadel',
    'apollo',
    'asiacloud',
  ];

  @override
  String get id => 'rivestream';

  @override
  String get label => 'Rive';

  @override
  bool get needsImdb => false;

  List<String>? _providers;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final providers = await _providerList();
    if (providers.isEmpty) return const [];

    final results = await Future.wait(
      providers.map((p) => _one(p, request).catchError((Object e) {
            log('rive/$p: $e');
            return const <ScrapedSource>[];
          })),
    );

    final out = [for (final list in results) ...list];
    if (out.isNotEmpty) {
      log('rive: ${out.length} stream(s) across ${providers.length} provider(s)');
    }
    return out;
  }

  Future<List<String>> _providerList() async {
    final cached = _providers;
    if (cached != null) return cached;
    try {
      final data = await fetchDynamic(
        _dio,
        '$_gateway?requestID=VideoProviderServices'
        '&secretKey=${Uri.encodeComponent(riveSecretKey(null))}',
        headers: const {'Referer': 'https://www.rivestream.app/'},
      );
      final list = data is Map ? data['data'] : null;
      final names = [
        if (list is List) ...list.whereType<String>(),
      ];
      _providers = names.isNotEmpty ? names : _defaults;
      return _providers!;
    } catch (e) {
      log('rive: provider list failed: $e');
      return _defaults;
    }
  }

  Future<List<ScrapedSource>> _one(String provider, ScrapeRequest req) async {
    final key = riveSecretKey('${req.tmdbId}');
    // primevids/citadel rotate a cache-buster every ~50 minutes.
    final cb = (provider == 'primevids' || provider == 'citadel')
        ? '&cb=${DateTime.now().millisecondsSinceEpoch ~/ 3000000}'
        : '';
    final referer = req.isTv
        ? 'https://www.rivestream.app/watch?type=tv&id=${req.tmdbId}'
            '&season=${req.season}&episode=${req.episode}'
        : 'https://www.rivestream.app/watch?type=movie&id=${req.tmdbId}';
    final params = req.isTv
        ? 'requestID=tvVideoProvider&id=${req.tmdbId}'
            '&season=${req.season}&episode=${req.episode}'
            '&service=$provider$cb&secretKey=${Uri.encodeComponent(key)}'
        : 'requestID=movieVideoProvider&id=${req.tmdbId}'
            '&service=$provider$cb&secretKey=${Uri.encodeComponent(key)}';
    final data = await fetchDynamic(
      _dio,
      '$_gateway?$params',
      headers: {'Referer': referer},
    );
    return parseRiveSources(provider, data, referer);
  }
}

/// Pure parser, kept out of the request so fixtures can cover it.
List<ScrapedSource> parseRiveSources(
  String provider,
  dynamic body,
  String referer,
) {
  if (body is! Map) return const [];
  final data = body['data'];
  if (data is! Map) return const [];
  final sources = data['sources'];
  if (sources is! List) return const [];

  final name = _displayName(provider);
  final out = <ScrapedSource>[];
  for (final raw in sources) {
    if (raw is! Map) continue;
    final url = raw['url']?.toString() ?? '';
    if (!url.startsWith('http')) continue;

    final format = raw['format']?.toString().toLowerCase() ?? '';
    final lower = url.toLowerCase();
    // `.txt` masters and `/m3u8?url=` proxies are HLS despite the suffix.
    final isHls = format == 'hls' ||
        format == 'm3u8' ||
        lower.contains('.m3u8') ||
        lower.contains('/m3u8') ||
        lower.contains('.txt');
    if (!isHls && !lower.contains('.mp4') && !lower.contains('.mkv')) continue;
    void add(ScrapedSource s) => out.add(s);

    final quality = raw['quality']?.toString().trim();
    final origin = raw['source']?.toString().trim();
    add(ScrapedSource(
      provider: 'Rive · $name',
      title: origin == null || origin.isEmpty || origin == name
          ? (quality == null || quality.isEmpty ? 'auto' : quality)
          : '$quality · $origin',
      url: url,
      headers: {'Referer': referer},
    ));
  }
  return out;
}

String _displayName(String provider) {
  const fixed = {'primevids': 'PrimeVids', 'asiacloud': 'AsiaCloud'};
  return fixed[provider] ??
      (provider.isEmpty
          ? provider
          : provider[0].toUpperCase() + provider.substring(1));
}
