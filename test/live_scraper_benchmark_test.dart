/// Live benchmark of every registered scraper: reliability, speed, quality.
///
/// Opt-in:
///   flutter test test/live_scraper_benchmark_test.dart \
///     --dart-define=LIVE_SCRAPER_TESTS=true \
///     --dart-define=BENCH_OUT=C:/path/bench.jsonl
///
/// One line of JSON per (scraper, title). The aggregator sorts sources by how
/// often they answer, how fast they answer, and what they offer when they do.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/data/source_settings.dart';

class _Title {
  const _Title(this.key, this.tmdbId, this.imdbId, this.type,
      {this.season = 1, this.episode = 1});
  final String key;
  final int tmdbId;
  final String imdbId;
  final String type;
  final int season;
  final int episode;
}

const _titles = <_Title>[
  _Title('matrix', 603, 'tt0133093', 'movie'),
  _Title('oblivion', 75612, 'tt0493464', 'movie'),
  _Title('interstellar', 157336, 'tt0816692', 'movie'),
  _Title('inception', 27205, 'tt1375666', 'movie'),
  _Title('dark-knight', 155, 'tt0468569', 'movie'),
  _Title('got-s1e1', 1399, 'tt0944947', 'tv', season: 1, episode: 1),
];

void main() {
  test('live scraper benchmark', () async {
    const enabled = bool.fromEnvironment('LIVE_SCRAPER_TESTS');
    if (!enabled) {
      // ignore: avoid_print
      print('skipped: pass --dart-define=LIVE_SCRAPER_TESTS=true');
      return;
    }
    const out = String.fromEnvironment('BENCH_OUT');
    final sink = out.isEmpty
        ? null
        : File(out).openWrite(mode: FileMode.write);

    for (final title in _titles) {
      final request = ScrapeRequest(
        tmdbId: title.tmdbId,
        type: title.type,
        imdbId: title.imdbId,
        season: title.season,
        episode: title.episode,
      );
      final started = DateTime.now();
      final rows = await Future.wait(
        kScraperFactories.entries.map((entry) async {
          final watch = Stopwatch()..start();
          var status = 'FAIL';
          var error = '';
          var count = 0;
          var heights = <int>[];
          var host = '';
          try {
            final found = await entry
                .value()
                .scrape(request)
                .timeout(const Duration(seconds: 25));
            count = found.length;
            status = found.isEmpty ? 'EMPTY' : 'OK';
            heights = [
              for (final s in found)
                if (ReleaseParser.parse(s.title).height != null)
                  ReleaseParser.parse(s.title).height!,
            ]..sort();
            if (found.isNotEmpty) host = _host(found.first.url);
          } catch (e) {
            error = e.runtimeType.toString();
          }
          watch.stop();
          return {
            'title': title.key,
            'source': entry.key,
            'status': status,
            'error': error,
            'count': count,
            'ms': watch.elapsedMilliseconds,
            'bestHeight': heights.isEmpty ? 0 : heights.last,
            'heights': heights,
            'host': host,
          };
        }),
      );
      final line = rows.map(jsonEncode).join('\n');
      sink?.writeln(line);
      // ignore: avoid_print
      print('${title.key}: ${rows.where((r) => r['status'] == 'OK').length}'
          '/${rows.length} answered in '
          '${DateTime.now().difference(started).inSeconds}s');
    }
    await sink?.flush();
    await sink?.close();
    // ignore: avoid_print
    print('written to $out');
  }, timeout: const Timeout(Duration(minutes: 25)));
}

String _host(String url) {
  try {
    return Uri.parse(url).host;
  } catch (_) {
    return '';
  }
}
