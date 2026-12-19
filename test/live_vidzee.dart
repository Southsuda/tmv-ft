// Manual: `flutter test test/live_vidzee.dart -r expanded`
//
// Proves the VidZee extraction path end to end against the live API: JSON →
// CDN playlist → first segment. Mirrors exactly what VidzeeScraper + the native
// player do, without a browser.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidzee_scraper.dart';

Future<(int, String, int)> get(String url, {Map<String, String>? headers, int cap = 4000}) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await c.getUrl(Uri.parse(url));
    headers?.forEach(req.headers.set);
    final res = await req.close().timeout(const Duration(seconds: 20));
    final b = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      total += chunk.length;
      if (b.length < cap) b.add(chunk);
    }
    return (res.statusCode, String.fromCharCodes(b.takeBytes()), total);
  } catch (e) {
    return (0, 'ERR $e', 0);
  } finally {
    c.close(force: true);
  }
}

void main() {
  final scraper = VidzeeScraper();

  test('movie: 27205 (Inception)', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 27205, type: 'movie'));
    expect(found, isNotEmpty);
    // ignore: avoid_print
    print('movie source: ${found.first.displayTitle} -> ${found.first.url}');
    final (code, body, bytes) = await get(found.first.url,
        headers: found.first.headers, cap: 200);
    // ignore: avoid_print
    print('playlist: $code bytes=$bytes extm3u=${body.contains('#EXTM3U')}');
    expect(code, 200);
    expect(body, contains('#EXTM3U'));

    final uri = body
        .split('\n')
        .map((l) => l.trim())
        .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
    if (uri.isNotEmpty) {
      final seg = uri.startsWith('http')
          ? uri
          : Uri.parse(found.first.url).resolve(uri).toString();
      final (sc, _, sb) = await get(seg, headers: found.first.headers, cap: 8);
      // ignore: avoid_print
      print('first segment: $sc ($sb bytes)');
      expect(sc, anyOf(200, 206));
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('tv: 1399 S1E1 (Game of Thrones)', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 1399, type: 'tv', season: 1, episode: 1));
    expect(found, isNotEmpty);
    final (code, body, bytes) = await get(found.first.url,
        headers: found.first.headers, cap: 200);
    // ignore: avoid_print
    print('tv playlist: $code bytes=$bytes extm3u=${body.contains('#EXTM3U')}');
    expect(code, 200);
    expect(body, contains('#EXTM3U'));
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('a title nobody has still returns cleanly, not an exception', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 1, type: 'movie'));
    // ignore: avoid_print
    print('nonexistent id -> ${found.length} source(s) '
        '${found.isEmpty ? "" : jsonEncode({'url': found.first.url})}');
    expect(found, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 2)));
}
