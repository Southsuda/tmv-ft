/// Extra torrent indexers — the structured-API ones.
///
/// What this is *not*: a port of `sayem314/torrent-indexer`. That project scrapes
/// HTML from 1337x, RARBG (dead since 2023), Zooqle, LimeTorrents and friends, and
/// none of that survives contact with a phone: 1337x answers Cloudflare's
/// "Just a moment…" 403 with a 5.6 KB challenge page to anything that is not a
/// real browser, exactly like VixSrc's playlist wall. RARBG and Zooqle are gone,
/// and LimeTorrents has moved domains twice.
///
/// So the three that ship are the ones with a real API and a stable shape:
///
///   * **YTS** (`yts.gg`, notice says the base is moving to
///     `movies-api.accel.li`) — movies only, but it has quality *per torrent*,
///     exact `size_bytes`, `seeds`/`peers` and a clean infohash.
///   * **EZTV** (`eztvx.to`) — TV only, keyed by IMDb id, with `size_bytes`,
///     `seeds`, `peers`, `season`/`episode` and a full magnet.
///   * **The Pirate Bay** (`apibay.org`) — everything, with `seeders`, `size`,
///     `info_hash` and an IMDb column; the widest net when the others miss.
///
/// Every parser here is pure and unit-tested against captured payloads
/// (`test/fixtures/`), so an upstream shape change fails a test instead of
/// silently emptying the picker.
library;

import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/debrid/release_info.dart';
import '../../shared/logger.dart';
import 'torrent_release.dart';


/// Numbers as either JSON numbers or numeric strings.
///
/// Not defensive paranoia: EZTV really does return `"size_bytes": "1200352510"`
/// and `"season": "2"` as **strings** while `seeds` is a real int, in the same
/// object. Casting `.as num?` there throws and takes the whole source down.
num? asNum(dynamic v) {
  if (v == null) return null;
  if (v is num) return v;
  if (v is String) return num.tryParse(v.trim());
  return null;
}

/// What every indexer is asked. [imdbId] is what EZTV needs; the others use the
/// title.
class TorrentQuery {
  const TorrentQuery({
    required this.itemType,
    required this.title,
    this.year,
    this.season = 1,
    this.episode = 1,
    this.imdbId,
  });

  final String itemType; // 'movie' | 'tv'
  final String title;
  final String? year;
  final int season;
  final int episode;
  final String? imdbId;

  bool get isTv => itemType == 'tv';

  /// `Inception 2010` for movies, `Breaking Bad S01E01` for TV.
  String get query => isTv
      ? '$title S${season.toString().padLeft(2, '0')}E${episode.toString().padLeft(2, '0')}'
      : [title, if (year != null && year!.isNotEmpty) year!].join(' ');
}

/// A source that answers [search] with ranked-agnostic releases.
class TorrentIndexer {
  const TorrentIndexer({required this.label, required this.search});

  final String label;
  final Future<List<TorrentRelease>> Function(TorrentQuery query) search;
}

// ── YTS ─────────────────────────────────────────────────────────────────────

const String kYtsBase = 'https://yts.gg';
const String kYtsBaseFallback = 'https://movies-api.accel.li';

/// `quality` is `720p` / `1080p` / `2160p`; `type` is `bluray` / `web`.
int? ytsHeight(String? quality) {
  final q = (quality ?? '').toLowerCase();
  if (q.startsWith('2160')) return 2160;
  if (q.startsWith('1440')) return 1440;
  if (q.startsWith('1080')) return 1080;
  if (q.startsWith('720')) return 720;
  if (q.startsWith('480')) return 480;
  return null;
}

/// One YTS `movie.torrents[]` entry → a release.
///
/// Real shape: `{hash, quality:"1080p", type:"bluray", video_codec:"x264",
/// seeds:78, peers:22, size:"1.07 GB", size_bytes:1148903752}`.
TorrentRelease? parseYtsTorrent(
  Map<String, dynamic> torrent, {
  required String title,
  required int? year,
}) {
  final hash = (torrent['hash'] as String?)?.trim().toLowerCase();
  if (hash == null || hash.length != 40) return null;
  final quality = torrent['quality'] as String?;
  final type = (torrent['type'] as String?) ?? '';
  final codec = (torrent['video_codec'] as String?) ?? '';
  final name = [
    title,
    if (year != null) '($year)',
    quality ?? '',
    if (type.isNotEmpty) type,
    if (codec.isNotEmpty) codec,
    'YTS',
  ].where((s) => s.isNotEmpty).join(' ');
  return TorrentRelease(
    title: name,
    infoHash: hash,
    provider: 'YTS',
    seeders: asNum(torrent['seeds'])?.toInt(),
    sizeBytes: asNum(torrent['size_bytes'])?.toInt(),
    height: ytsHeight(quality),
  );
}

List<TorrentRelease> parseYtsListMovies(Map<String, dynamic> json) {
  final data = json['data'];
  if (data is! Map) return const [];
  final movies = data['movies'];
  if (movies is! List) return const [];
  final out = <TorrentRelease>[];
  for (final m in movies) {
    if (m is! Map) continue;
    final map = m.cast<String, dynamic>();
    final title = (map['title_long'] as String?) ??
        (map['title'] as String?) ??
        'Unknown';
    final year = asNum(map['year'])?.toInt();
    final torrents = map['torrents'];
    if (torrents is! List) continue;
    for (final t in torrents) {
      if (t is! Map) continue;
      final release = parseYtsTorrent(t.cast<String, dynamic>(),
          title: title, year: year);
      if (release != null) out.add(release);
    }
  }
  return out;
}

class YtsSource {
  YtsSource(this._dio);
  final Dio _dio;

  Future<List<TorrentRelease>> search(TorrentQuery q) async {
    // Movies only: YTS has no episodic content at all.
    if (q.isTv || q.title.trim().isEmpty) return const [];
    for (final base in [kYtsBase, kYtsBaseFallback]) {
      try {
        final res = await _dio.getUri<Map<String, dynamic>>(
          Uri.parse('$base/api/v2/list_movies.json').replace(queryParameters: {
            'query_term': q.title,
            'limit': '20',
            'sort_by': 'seeds',
          }),
        );
        final data = res.data;
        if (data == null) continue;
        final list = parseYtsListMovies(data);
        log('yts: ${list.length} release(s) for "${q.title}" via $base');
        return list;
      } catch (e) {
        log('yts: $base failed: $e');
      }
    }
    return const [];
  }
}

// ── EZTV ────────────────────────────────────────────────────────────────────

const String kEztvBase = 'https://eztvx.to';

/// `{hash, filename, magnet_url, size_bytes, seeds, peers, season, episode}`.
TorrentRelease? parseEztvTorrent(Map<String, dynamic> json) {
  final hash = (json['hash'] as String?)?.trim().toLowerCase();
  if (hash == null || hash.length != 40) return null;
  final filename = (json['filename'] as String?) ?? '';
  if (filename.isEmpty) return null;
  return TorrentRelease(
    title: filename,
    infoHash: hash,
    provider: 'EZTV',
    fileName: filename,
    seeders: asNum(json['seeds'])?.toInt(),
    sizeBytes: asNum(json['size_bytes'])?.toInt(),
    height: ReleaseParser.parse(filename).height,
    magnet: json['magnet_url'] as String?,
  );
}

/// EZTV answers `?imdb_id=` with **the latest torrents across all shows**: the
/// parameter is ignored server-side (verified — asking for Breaking Bad returns
/// Boston Blue and Fire Country). The rows do carry their own numeric
/// `imdb_id`, so the filter has to happen here, on `tt<numeric id>`, and a row
/// that cannot be identified is dropped rather than guessed.
///
/// This is not paranoia: without it the picker offered a Breaking Bad search a
/// 2026 episode of *Newlyweds* labelled as a match.
List<TorrentRelease> parseEztvGetTorrents(
  Map<String, dynamic> json, {
  String? imdbId,
  int? season,
  int? episode,
}) {
  final torrents = json['torrents'];
  if (torrents is! List) return const [];
  final wanted = (imdbId ?? '').trim().toLowerCase();
  final out = <TorrentRelease>[];
  for (final t in torrents) {
    if (t is! Map) continue;
    final map = t.cast<String, dynamic>();
    if (wanted.isNotEmpty) {
      final raw = map['imdb_id'];
      final numeric = asNum(raw)?.toInt().toString() ??
          (raw is String ? raw.replaceFirst(RegExp(r'^tt'), '') : null);
      if (numeric == null || numeric.isEmpty) continue;
      if ('tt$numeric' != wanted) continue;
    }
    if (season != null) {
      final s = asNum(map['season'])?.toInt();
      if (s != null && s != season) continue;
    }
    if (episode != null) {
      final e = asNum(map['episode'])?.toInt();
      if (e != null && e != episode) continue;
    }
    final release = parseEztvTorrent(map);
    if (release != null) out.add(release);
  }
  return out;
}

class EztvSource {
  EztvSource(this._dio);
  final Dio _dio;

  Future<List<TorrentRelease>> search(TorrentQuery q) async {
    // Keyed by IMDb id: without one there is no endpoint to call.
    final imdb = q.imdbId;
    if (!q.isTv || imdb == null || !imdb.startsWith('tt')) return const [];
    try {
      final res = await _dio.getUri<Map<String, dynamic>>(
        Uri.parse('$kEztvBase/api/get-torrents').replace(queryParameters: {
          'imdb_id': imdb,
          'limit': '100',
          'page': '1',
        }),
      );
      final data = res.data;
      if (data == null) return const [];
      final list = parseEztvGetTorrents(
        data,
        imdbId: imdb,
        season: q.season,
        episode: q.episode,
      );
      // Say how much was thrown away: a show that is not in EZTV's recent feed
      // contributes nothing, and that should be visible in the log rather than
      // looking like the source is broken.
      final raw = (data['torrents'] as List?)?.length ?? 0;
      log('eztv: ${list.length} release(s) for $imdb S${q.season}E${q.episode} '
          '($raw recent row(s) screened)');
      return list;
    } catch (e) {
      log('eztv: failed: $e');
      return const [];
    }
  }
}

// ── The Pirate Bay (apibay) ─────────────────────────────────────────────────

const String kPirateBayApi = 'https://apibay.org';

/// apibay's "nothing found" row is a real object with a zeroed hash, not an
/// empty list — treating it as a result would put a dead 0-byte torrent in the
/// picker.
bool _isPlaceholder(Map<String, dynamic> row) {
  final name = (row['name'] as String?) ?? '';
  final hash = (row['info_hash'] as String?) ?? '';
  return name.toLowerCase().contains('no results returned') ||
      hash.replaceAll('0', '').isEmpty;
}

/// Video categories are 2xx (movies 2xx, TV 205, HD 207/208).
bool _isVideoCategory(String? category) {
  final c = category ?? '';
  return c.startsWith('2');
}

List<TorrentRelease> parsePirateBayResponse(List<dynamic> json) {
  final out = <TorrentRelease>[];
  for (final row in json) {
    if (row is! Map) continue;
    final map = row.cast<String, dynamic>();
    if (_isPlaceholder(map)) continue;
    if (!_isVideoCategory(map['category'] as String?)) continue;
    final hash = (map['info_hash'] as String?)?.trim().toLowerCase();
    if (hash == null || hash.length != 40) continue;
    final name = ((map['name'] as String?) ?? '').trim();
    if (name.isEmpty) continue;
    final parsed = ReleaseParser.parse(name);
    out.add(TorrentRelease(
      title: name,
      infoHash: hash,
      provider: 'The Pirate Bay',
      seeders: int.tryParse((map['seeders'] as String?) ?? ''),
      sizeBytes: int.tryParse((map['size'] as String?) ?? ''),
      height: parsed.height,
      hdr: parsed.hdr,
      remux: parsed.remux,
      dolbyVision: parsed.dolbyVision,
    ));
  }
  return out;
}

class PirateBaySource {
  PirateBaySource(this._dio);
  final Dio _dio;

  Future<List<TorrentRelease>> search(TorrentQuery q) async {
    if (q.title.trim().isEmpty) return const [];
    try {
      final res = await _dio.getUri<List<dynamic>>(
        Uri.parse('$kPirateBayApi/q.php').replace(queryParameters: {
          'q': q.query,
          'cat': '0',
        }),
        options: Options(responseType: ResponseType.json),
      );
      final data = res.data;
      if (data == null) return const [];
      final list = parsePirateBayResponse(data);
      log('tpb: ${list.length} release(s) for "${q.query}"');
      return list;
    } catch (e) {
      log('tpb: failed: $e');
      return const [];
    }
  }
}

/// apibay answers with a JSON array; Dio sometimes hands back the raw string.
List<dynamic> decodeJsonList(dynamic body) {
  if (body is List) return body;
  if (body is String && body.trim().startsWith('[')) {
    final decoded = jsonDecode(body);
    if (decoded is List) return decoded;
  }
  return const [];
}
