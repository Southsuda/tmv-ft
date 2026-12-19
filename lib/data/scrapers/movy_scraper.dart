/// Movy — the primary source: 17 city-named shards behind one API.
///
/// ```text
/// GET db.wecollege.net/3/{movie|tv}/{tmdb}?append_to_response=…&language=en
///     → title/year/imdbId/seasons (+ German title for the Berlin shard)
/// GET api.wecollege.net/seed?mediaId={tmdb} → {"seed": …}
/// GET api.wecollege.net/{shard}/sources?title=&mediaType=&year=&tmdbId=
///     &enc=2&seed=[&imdbId][&seasonId&episodeId&totalSeasons][&altTitle][&language=german]
///     → `mvm1`-encrypted JSON: {sources: [{url|file, quality|label}], playlist?}
/// ```
///
/// The cipher is reimplemented here from its documented arithmetic (FNV +
/// mixing + 61-slot keystream, `mvm1` magic check); the code is original, only
/// the wire behavior matches. DASH manifests are returned as-is — the source
/// splits them per quality to dodge slow ffmpeg opens, but the player opens
/// the master directly and that only costs startup time, not playback.
///
/// Known runtime risk: `api.wecollege.net/seed` answers Cloudflare 403 from
/// some regions/IPs. When the seed is unreachable the whole source is empty
/// (logged, never fatal).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

// ---------------------------------------------------------------------------
// mvm1 stream cipher (reimplemented).
//
// All arithmetic is 32-bit unsigned; Dart ints are 64-bit, so every step is
// masked. `>>` on these masked (non-negative) values is a logical shift.
// ---------------------------------------------------------------------------

const int _mask32 = 0xFFFFFFFF;
const int _slots = 61;
const int _ms = 2654435769;
const int _accXor = 2779096485;
const List<int> _magic = [109, 118, 109, 49]; // "mvm1"

int _rotl32(int v, int n) {
  n &= 31;
  v &= _mask32;
  if (n == 0) return v;
  return ((v << n) | (v >> (32 - n))) & _mask32;
}

int _mix32(int l) {
  l = (l ^ (l >> 16)) & _mask32;
  l = (l * 2246822507) & _mask32;
  l = (l ^ (l >> 13)) & _mask32;
  l = (l * 3266489909) & _mask32;
  return (l ^ (l >> 16)) & _mask32;
}

int _fnv32(String s) {
  var o = 2166136261;
  for (final c in s.codeUnits) {
    o = ((o ^ c) * 16777619) & _mask32;
  }
  return _mix32(o);
}

class _MovyKeystream {
  _MovyKeystream(String seed, int tmdbId) {
    var i = _mix32(_fnv32(seed) ^ _mix32((tmdbId ^ _ms) & _mask32));
    for (var r = 0; r < 8; r++) {
      final n = i % _slots;
      i = _rotl32((i + _ms) & _mask32, 7 + (r & 7));
      _s[n] = (i ^ _mix32(i)) & _mask32;
      _present[n] = true;
      i = _mix32((i + n) & _mask32);
    }
    _acc = _mix32(i ^ _accXor);
  }

  final List<int> _s = List<int>.filled(_slots, 0);
  final List<bool> _present = List<bool>.filled(_slots, false);
  int _acc = 0;

  int next(int offset) {
    final r = _acc % _slots;
    final neg = _present[r] ? _mask32 : 0;
    final x = (_s[r] ^ ((_ms * (offset + 1)) & _mask32)) & _mask32;
    var g = ((_acc ^ x) | (_acc & x & neg)) & _mask32;
    g = (_rotl32((g + _acc) & _mask32, r & 31) ^ _rotl32(_acc, (r * 7) & 31)) & _mask32;
    _acc = _mix32((g + _ms) & _mask32);
    _s[r] = _acc;
    _present[r] = true;
    return _acc;
  }
}

/// Decrypts one `sources` response. Throws [FormatException] when the
/// `mvm1` magic does not match (wrong seed/key), so callers can distinguish
/// "bad cipher" from "no streams".
String movyDecrypt(String enc, String seed, int tmdbId) {
  var b64 = enc.replaceAll('-', '+').replaceAll('_', '/');
  if (b64.length % 4 != 0) b64 += '=' * (4 - b64.length % 4);
  final raw = Uint8List.fromList(base64Decode(b64));
  final st = _MovyKeystream(seed, tmdbId);
  var cursor = 0, offset = 0;
  while (cursor < raw.length) {
    final d = st.next(offset++);
    for (var k = 0; k < 4 && cursor < raw.length; k++) {
      raw[cursor++] ^= (d >> (8 * k)) & 0xFF;
    }
  }
  for (var i = 0; i < 4; i++) {
    if (raw[i] != _magic[i]) throw const FormatException('movy: magic mismatch');
  }
  return utf8.decode(raw.sublist(4), allowMalformed: true);
}

// ---------------------------------------------------------------------------
// Shards. `key` is the watch-party stable name, `audio` the dub language,
// `extra` per-shard query additions.
// ---------------------------------------------------------------------------

class _Shard {
  const _Shard(this.shard, this.name, this.key,
      {this.audio, this.extra = const {}, this.altTitle = false, this.germanTitle = false});

  final String shard;
  final String name;
  final String key;
  final String? audio;
  final Map<String, String> extra;
  final bool altTitle;
  final bool germanTitle;
}

const List<_Shard> _shards = [
  _Shard('miami', 'Miami', 'Aurora'),
  _Shard('boise', 'Boise', 'Borealis'),
  _Shard('nashville', 'Nashville', 'Comet'),
  _Shard('chicago', 'Chicago', 'Drift', altTitle: true),
  _Shard('vegas', 'Vegas', 'Ember'),
  _Shard('reno', 'Reno', 'Flux'),
  _Shard('oakland', 'Oakland', 'Glacier'),
  _Shard('seattle', 'Seattle', 'Halo'),
  _Shard('phoenix', 'Phoenix', 'Ion'),
  _Shard('atlanta', 'Atlanta', 'Juniper'),
  _Shard('portland', 'Portland', 'Kestrel'),
  _Shard('austin', 'Austin', 'Lumen'),
  _Shard('munich', 'Munich', 'Meridian', audio: 'German', extra: {'language': 'german'}),
  _Shard('berlin', 'Berlin', 'Nova', audio: 'German', germanTitle: true),
  _Shard('paris', 'Paris', 'Orbit', audio: 'French'),
  _Shard('delhi', 'Delhi', 'Prism', audio: 'Hindi'),
  _Shard('cancun', 'Cancun', 'Quasar', audio: 'Spanish'),
];

class MovyScraper implements StreamScraper {
  /// Both hosts sit behind Cloudflare and answer the block page to a bare
  /// request (403, HTML): the seed call with a mobile UA and no Referer is
  /// exactly what the app used to send, which is why Movy returned nothing.
  /// The site's own origin plus a desktop UA answers 200 (verified live
  /// 2026-11-16 against `api.wecollege.net/seed` and the shard endpoint).
  static const _requestHeaders = {
    'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
        '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36',
    'Referer': 'https://www.movy.sx/',
    'Origin': 'https://www.movy.sx',
    'Accept': 'application/json, text/plain, */*',
  };

  MovyScraper({Dio? dio})
      : _dio = dio ?? newScraperDio(extraHeaders: _requestHeaders);

  final Dio _dio;

  static const _metaBase = 'https://db.wecollege.net/3';
  static const _apiBase = 'https://api.wecollege.net';

  /// Playback headers for every Movy stream.
  static const playbackHeaders = {
    'Referer': 'https://www.vidy.st/',
    'Origin': 'https://www.vidy.st',
    'User-Agent': kScraperUserAgent,
  };

  @override
  String get id => 'movy';

  @override
  String get label => 'Movy';

  @override
  bool get needsImdb => false;

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    final type = request.isTv ? 'tv' : 'movie';
    final meta = await _meta(request, type);
    final seed = await _seed(request.tmdbId);
    if (seed == null || seed.isEmpty) {
      log('scraper movy: no seed (api.wecollege.net may be region-blocked)');
      return const [];
    }
    // Ask the shards in waves of six and stop at the first wave that answers.
    // All seventeen at once takes 12-20 s on a phone, which is past the
    // registry's 12 s cap — Movy then contributed nothing to the list even
    // though it had streams. The first wave covers the English servers, which
    // is what the list needs; later waves only run when the earlier ones are
    // empty (a dub-only or obscure title).
    final all = <ScrapedSource>[];
    for (var i = 0; i < _shards.length && all.isEmpty; i += 6) {
      final wave = _shards.skip(i).take(6);
      final results = await Future.wait(
        wave.map((s) => _shard(s, request, type, meta, seed).catchError((Object e) {
              log('scraper movy/${s.shard}: $e');
              return const <ScrapedSource>[];
            })),
      );
      all.addAll([for (final list in results) ...list]);
    }
    all.sort((a, b) => _rankOf(b.title).compareTo(_rankOf(a.title)));
    if (all.isNotEmpty) log('scraper movy: ${all.length} stream(s)');
    return all;
  }

  /// Seed values per title, short-lived: the seed is what the shard request
  /// signs against, and re-fetching it on every open cost a round trip for a
  /// value that does not change.
  static final Map<int, ({String seed, DateTime at})> _seedCache = {};
  static const Duration _seedTtl = Duration(minutes: 10);

  Future<_Meta> _meta(ScrapeRequest request, String type) async {
    final knownTitle = request.title;
    final knownYear = request.year;
    if (knownTitle != null &&
        knownTitle.isNotEmpty &&
        knownYear != null &&
        knownYear.isNotEmpty) {
      // movy only needs these three fields; the caller has them, so the
      // wecollege metadata call (which is also the region-blocked one) can be
      // skipped entirely.
      return _Meta(
        title: knownTitle,
        year: knownYear,
        imdbId: request.imdbId ?? '',
        totalSeasons: '1',
        titleGerman: knownTitle,
      );
    }
    try {
      final append = request.isTv ? 'external_ids,translations' : 'credits,external_ids,translations';
      final data = await fetchDynamic(
        _dio,
        '$_metaBase/$type/${request.tmdbId}?append_to_response=$append&language=en',
      );
      if (data is! Map) return const _Meta.empty();
      final title = ((request.isTv ? data['name'] : data['title']) ?? '').toString();
      final date = ((request.isTv ? data['first_air_date'] : data['release_date']) ?? '').toString();
      final ext = data['external_ids'];
      final trans = (data['translations'] is Map ? data['translations']['translations'] : null);
      var german = '';
      if (trans is List) {
        for (final t in trans) {
          if (t is Map && t['iso_639_1'] == 'de') {
            final d = t['data'];
            if (d is Map) german = (d['title'] ?? d['name'] ?? '').toString();
          }
        }
      }
      final seasons = data['number_of_seasons']?.toString() ?? '1';
      return _Meta(
        title: title,
        year: date.length >= 4 ? date.substring(0, 4) : date,
        imdbId: request.imdbId ??
            (ext is Map ? (ext['imdb_id'] ?? '').toString() : ''),
        totalSeasons: request.isTv ? seasons : '1',
        titleGerman: german.isEmpty ? title : german,
      );
    } catch (e) {
      log('scraper movy: meta failed: $e');
      return const _Meta.empty();
    }
  }

  Future<String?> _seed(int tmdbId) async {
    final hit = _seedCache[tmdbId];
    if (hit != null && DateTime.now().difference(hit.at) < _seedTtl) {
      return hit.seed;
    }
    try {
      final data = await fetchDynamic(_dio, '$_apiBase/seed?mediaId=$tmdbId');
      if (data is Map) {
        final seed = data['seed']?.toString();
        if (seed != null && seed.isNotEmpty) {
          _seedCache[tmdbId] = (seed: seed, at: DateTime.now());
        }
        return seed;
      }
      return null;
    } catch (e) {
      log('scraper movy: seed failed: $e');
      return null;
    }
  }

  Future<List<ScrapedSource>> _shard(
    _Shard s,
    ScrapeRequest request,
    String type,
    _Meta meta,
    String seed,
  ) async {
    // Raw values — `Uri.replace` encodes them once. Pre-encoding here would
    // double-encode titles with spaces.
    final p = <String, String>{
      'title': meta.title,
      'mediaType': type,
      'year': meta.year,
      'tmdbId': '${request.tmdbId}',
      'enc': '2',
      'seed': seed,
      if (meta.imdbId.isNotEmpty) 'imdbId': meta.imdbId,
      if (request.isTv) ...{
        'seasonId': '${request.season ?? 1}',
        'episodeId': '${request.episode ?? 1}',
        'totalSeasons': meta.totalSeasons,
      },
      if (s.altTitle && meta.title.isNotEmpty) 'altTitle': meta.title,
      if (s.germanTitle && meta.titleGerman.isNotEmpty)
        'altTitle': meta.titleGerman,
      ...s.extra,
    };
    final uri = Uri.parse('$_apiBase/${s.shard}/sources').replace(queryParameters: p);
    final data = await fetchDynamic(_dio, uri.toString());
    if (data is! String || data.trim().isEmpty) return const [];
    Map<String, dynamic> json;
    try {
      final decoded = movyDecrypt(data.trim(), seed, request.tmdbId);
      final parsed = jsonDecode(decoded);
      if (parsed is! Map) return const [];
      json = parsed.cast<String, dynamic>();
    } catch (e) {
      log('scraper movy/${s.shard}: decrypt failed: $e');
      return const [];
    }
    final out = parseMovySources(json, serverName: s.name, audio: s.audio);
    if (out.isEmpty) return const [];
    // Best two per shard, highest quality first. This sorted ascending and then
    // took the first two, so every shard contributed its **lowest** qualities —
    // Movy never offered 1080p (or 4K) while VyseTV played 1080p from the same
    // Miami shard.
    out.sort((a, b) => _rankOf(b.title).compareTo(_rankOf(a.title)));
    return out.take(2).toList();
  }
}

/// Pure parser for a decrypted `sources` payload. Kept out of the request so
/// fixtures can cover it: quality labels, server names, dub audio in titles.
List<ScrapedSource> parseMovySources(
  Map<String, dynamic> json, {
  required String serverName,
  String? audio,
}) {
  final out = <ScrapedSource>[];
  final seen = <String>{};
  final rawSources = json['sources'];
  final entries = rawSources is List ? rawSources : const [];
  for (final entry in entries) {
    if (entry is! Map) continue;
    final url = (entry['url'] ?? entry['file'])?.toString() ?? '';
    if (url.isEmpty || !seen.add(url)) continue;
    final quality = _quality(
      '${entry['quality'] ?? entry['label'] ?? ''}',
      url,
    );
    final title = [
      quality.isEmpty ? 'Auto' : quality,
      if (audio != null) audio,
    ].join(' · ');
    out.add(ScrapedSource(
      provider: 'Movy · $serverName',
      title: title,
      url: url,
      headers: MovyScraper.playbackHeaders,
    ));
  }
  out.sort((a, b) => _rankOf(b.title).compareTo(_rankOf(a.title)));
  return out;
}

class _Meta {
  const _Meta({
    required this.title,
    required this.year,
    required this.imdbId,
    required this.totalSeasons,
    required this.titleGerman,
  });

  const _Meta.empty()
      : title = '',
        year = '',
        imdbId = '',
        totalSeasons = '1',
        titleGerman = '';

  final String title;
  final String year;
  final String imdbId;
  final String totalSeasons;
  final String titleGerman;
}

String _quality(String raw, String url) {
  if (raw.contains('4K') || raw.contains('2160') || url.contains('2160p')) {
    return '4K';
  }
  for (final q in ['1080', '720', '480', '360']) {
    if (raw.contains(q)) return '${q}p';
  }
  return '';
}

int _rankOf(String title) {
  if (title.startsWith('4K')) return 5;
  if (title.contains('1080')) return 4;
  if (title.contains('720')) return 3;
  if (title.contains('480')) return 2;
  if (title.contains('360')) return 1;
  return 0;
}
