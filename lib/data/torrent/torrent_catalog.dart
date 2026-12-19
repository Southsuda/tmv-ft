/// Where the picker's list comes from.
///
/// Five indexers, all queried at once, merged and deduped. Each one contributes
/// what it is good at, and none of them can fail the search:
///
///   * **Torrentio** — the Stremio addon: IMDb-keyed, gives quality, size,
///     seeders and the filename per stream (covers movies and TV).
///   * **Knaben** — a JSON search API with numeric `liveSeeders`/`bytes`, no
///     IMDb id needed.
///   * **YTS** — movies only, but real per-torrent quality/size/seed counts.
///   * **EZTV** — TV only, keyed by IMDb id, one row per episode release.
///   * **The Pirate Bay** (apibay) — the widest net for both.
///
/// 1337x is deliberately absent: it answers Cloudflare's challenge (403) to
/// anything that is not a real browser, so a phone cannot scrape it any more
/// than it can scrape VixSrc's playlist.
library;

import 'dart:async';

import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'torrent_release.dart';
import 'torrent_sources.dart';

/// Result of a search, with enough provenance for the UI to be honest about it.
class TorrentSearchResult {
  const TorrentSearchResult({
    required this.releases,
    required this.sources,
    required this.failures,
  });

  final List<TorrentRelease> releases;

  /// Indexers that answered with at least one release.
  final List<String> sources;

  /// `YTS: timed out` and friends, shown in the empty state.
  final List<String> failures;

  bool get isEmpty => releases.isEmpty;
  bool get allFailed => releases.isEmpty && failures.isNotEmpty;
}

const String kTorrentioBase = 'https://torrentio.strem.fun';
const String kKnabenSearchUrl = 'https://api.knaben.org/v1';

/// One slow indexer must not hold the picker hostage: the whole list is useless
/// until every source has landed or given up.
const Duration kSourceBudget = Duration(seconds: 14);

const Map<String, String> _browserHeaders = {
  // Plain Dio/`Dart` user agents get 403s from several of these.
  'User-Agent': 'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36',
  'Accept': 'application/json,*/*',
};

class TorrentCatalog {
  TorrentCatalog({Dio? dio})
      : _dio = dio ??
            Dio(BaseOptions(
              connectTimeout: const Duration(seconds: 10),
              receiveTimeout: const Duration(seconds: 15),
              headers: _browserHeaders,
            ));

  final Dio _dio;

  Future<TorrentSearchResult> search({
    required String itemType,
    required String title,
    String? imdbId,
    String? year,
    int season = 1,
    int episode = 1,
  }) async {
    final query = TorrentQuery(
      itemType: itemType,
      title: title,
      year: year,
      season: season,
      episode: episode,
      imdbId: imdbId,
    );

    final failures = <String>[];
    final sources = <String>[];
    final collected = <TorrentRelease>[];

    Future<void> run(
      String label,
      Future<List<TorrentRelease>> Function() task,
    ) async {
      try {
        final releases = await task().timeout(kSourceBudget);
        if (releases.isEmpty) return;
        collected.addAll(releases);
        sources.add(label);
      } on TimeoutException {
        failures.add('$label: timed out');
      } catch (e) {
        failures.add('$label: ${_short(e)}');
      }
    }

    await Future.wait([
      run('Torrentio', () => _torrentio(query)),
      run('Knaben', () => _knaben(query)),
      run('YTS', () => YtsSource(_dio).search(query)),
      run('EZTV', () => EztvSource(_dio).search(query)),
      run('TPB', () => PirateBaySource(_dio).search(query)),
    ]);

    final merged = sortReleases(dedupeReleases(collected), TorrentSort.seeders);
    log('torrent search: ${merged.length} release(s) from '
        '${sources.join('+')}${failures.isEmpty ? '' : ' (failed: ${failures.join('; ')})'}');
    return TorrentSearchResult(
      releases: merged,
      sources: sources,
      failures: failures,
    );
  }

  Future<List<TorrentRelease>> _torrentio(TorrentQuery q) async {
    final imdbId = q.imdbId;
    if (imdbId == null || !imdbId.startsWith('tt')) return const [];
    final path = q.isTv
        ? '/stream/series/$imdbId:${q.season}:${q.episode}.json'
        : '/stream/movie/$imdbId.json';
    final res = await _dio
        .getUri<Map<String, dynamic>>(Uri.parse('$kTorrentioBase$path'));
    final data = res.data;
    if (data == null) return const [];
    final releases = parseTorrentioResponse(data);
    log('torrentio: ${releases.length} stream(s) for $path');
    return releases;
  }

  Future<List<TorrentRelease>> _knaben(TorrentQuery q) async {
    final queries = q.isTv
        ? [
            q.query,
            '${q.title} S${q.season.toString().padLeft(2, '0')}',
          ]
        : [
            if (q.year != null && q.year!.isNotEmpty) '${q.title} ${q.year}'
            else q.title,
            q.title,
          ];

    final seen = <String>{};
    final out = <TorrentRelease>[];
    for (final query in queries) {
      if (query.trim().isEmpty || !seen.add(query)) continue;
      final res = await _dio.postUri<Map<String, dynamic>>(
        Uri.parse(kKnabenSearchUrl),
        data: {
          'query': query,
          'search_type': '100%',
          'search_field': 'title',
          'order_by': 'seeders',
          'order_direction': 'desc',
          'from': 0,
          'size': 60,
          'hide_unsafe': true,
          'hide_xxx': true,
        },
      );
      final data = res.data;
      if (data == null) continue;
      final hits = parseKnabenHits(data);
      log('knaben: ${hits.length} release(s) for "$query"');
      out.addAll(hits);
      // A title query that already produced a swarm does not need its fallback
      // — the second query is there for the "no year" case, not to double the list.
      if (out.isNotEmpty) break;
    }
    return out;
  }

  static String _short(Object e) {
    if (e is DioException) {
      final t = e.type;
      if (t == DioExceptionType.connectionTimeout ||
          t == DioExceptionType.receiveTimeout) {
        return 'timed out';
      }
      if (t == DioExceptionType.connectionError) return 'unreachable';
      return 'HTTP ${e.response?.statusCode ?? 'error'}';
    }
    return e.toString().split('\n').first;
  }
}
