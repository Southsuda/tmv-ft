// Manual: `flutter test test/live_hexa.dart -r expanded`
//
// Proves the Hexa chain against the live services: challenge token → encrypted
// `images` payload → `dec-hexa` → m3u8 → first segment.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/hexa_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';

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
  final scraper = HexaScraper();

  test('movie 27205 resolves to a playable playlist', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 27205, type: 'movie'));
    // ignore: avoid_print
    print('hexa sources: ${found.map((s) => s.displayTitle).toList()}');
    expect(found, isNotEmpty);
    final (code, body, bytes) = await get(found.first.url, cap: 200);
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
      final (sc, _, sb) = await get(seg, cap: 8);
      // ignore: avoid_print
      print('first segment: $sc ($sb bytes)');
      expect(sc, anyOf(200, 206));
    }
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('tv 1399 S1E1 resolves too', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 1399, type: 'tv', season: 1, episode: 1));
    // ignore: avoid_print
    print('hexa tv sources: ${found.length}');
    expect(found, isNotEmpty);
    final (code, body, _) = await get(found.first.url, cap: 200);
    expect(code, 200);
    expect(body, contains('#EXTM3U'));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('an unknown title returns nothing instead of throwing', () async {
    final found = await scraper.scrape(
        const ScrapeRequest(tmdbId: 1, type: 'movie'));
    // ignore: avoid_print
    print('unknown id -> ${found.length} source(s)');
    expect(found, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
