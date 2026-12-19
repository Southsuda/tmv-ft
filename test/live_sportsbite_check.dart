/// Live end-to-end check for the SportsBite pipeline (SPORTSBITE_METHOD.md):
/// schedule → resolve → shell → `/k/` → `/v/` → first segment bytes.
///
/// Run: `flutter test test/live_sportsbite_check.dart`
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart'
    show DioRbFetcher, RbHttpResponse;
import 'package:tmovies_flutter/services/sports/sportsbite_service.dart';

void main() {
  test('live: schedule lists events with streams', () async {
    final sb = SportsBiteService();
    final events = await sb.loadEvents(status: 'live');
    expect(events, isNotEmpty, reason: 'no live events on /api/schedule');

    final withStreams = events.where((e) => e.rawSourceKey != null).toList();
    expect(withStreams, isNotEmpty, reason: 'no event carries streams[]');
    // ignore: avoid_print
    print(
      'live: ${events.length} live events, e.g. "${withStreams.first.title}" '
      '(${withStreams.first.league})',
    );
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('live: a live event resolves to a playable master playlist', () async {
    final sb = SportsBiteService();
    final events = await sb.loadEvents(status: 'live');
    expect(events, isNotEmpty, reason: 'no live events on /api/schedule');

    // Channels warm up individually (503 `channel warming` while their
    // upstream reconnects), so walk several events until one answers — the
    // same patience their own player has.
    SportStreamSource? feed;
    final notes = <String>[];
    for (final target in events) {
      if (target.rawSourceKey == null) continue;
      final feeds = await sb.resolveStreams(target.rawSourceKey!);
      final good = feeds.where((f) => f.playable);
      if (good.isNotEmpty) {
        feed = good.first;
        // ignore: avoid_print
        print('live: warm channel found on "${target.title}"');
        break;
      }
      notes.add('${target.title}: '
          '${feeds.isEmpty ? 'no feeds' : feeds.map((f) => f.note).join(', ')}');
      if (notes.length >= 4) break;
    }
    expect(
      feed,
      isNotNull,
      reason: 'no warm channel among ${notes.length} live events:\n'
          '${notes.join('\n')}',
    );

    // The player's own view: master → variant must both answer as HLS.
    // A transient warm-up 503 here gets the same short patience the service
    // gives it — the channel was proven warm seconds ago.
    final f = feed!;
    final fetch = DioRbFetcher().call;
    Future<RbHttpResponse> fetchHls(String url) async {
      var last = await fetch(url, headers: {'user-agent': SportsBiteService.browserUa});
      for (var i = 0; i < 2 && !last.ok; i++) {
        await Future.delayed(const Duration(seconds: 2));
        last = await fetch(url, headers: {'user-agent': SportsBiteService.browserUa});
      }
      return last;
    }

    final master = await fetchHls(f.url);
    expect(master.ok, isTrue, reason: 'master http ${master.status}');
    final masterBody = utf8.decode(master.body, allowMalformed: true);
    expect(masterBody, contains('#EXTM3U'));

    final variantPath = SportsBiteService.pickVariant(masterBody);
    expect(variantPath, isNotNull);
    final variantUrl = variantPath!.startsWith('http')
        ? variantPath
        : variantPath.startsWith('/')
            ? '${SportsBiteService.embedBase}$variantPath'
            : '${f.url.substring(0, f.url.lastIndexOf('/'))}/$variantPath';
    final variant = await fetchHls(variantUrl);
    expect(variant.ok, isTrue, reason: 'variant http ${variant.status}');
    final variantBody = utf8.decode(variant.body, allowMalformed: true);
    expect(variantBody, contains('#EXTM3U'));

    // Segments need no UA at all — grab the first one and check it is MPEG-TS.
    final segLine = const LineSplitter()
        .convert(variantBody)
        .map((l) => l.trim())
        .firstWhere((l) => l.startsWith('http'), orElse: () => '');
    expect(segLine, isNotEmpty, reason: 'media playlist lists no segment');
    final seg = await fetch(segLine);
    expect(seg.ok, isTrue, reason: 'segment http ${seg.status}');
    expect(seg.body, isNotEmpty);
    expect(seg.body.first, 0x47, reason: 'not an MPEG-TS sync byte');
    // ignore: avoid_print
    print(
      'live: segment ${seg.body.length} bytes, ts=0x'
      '${seg.body.first.toRadixString(16)} ✓ (no UA, no referer)',
    );
  }, timeout: const Timeout(Duration(minutes: 4)));
}
