@Tags(['live'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/livetv_service.dart';

/// Live probe against livetv.sx — run with:
///   flutter test test/livetv/livetv_service_live_test.dart
void main() {
  final svc = LivetvService();

  test('RSS loads events with livetv keys', () async {
    final events = await svc.loadEvents();
    expect(events, isNotEmpty, reason: 'RSS should list upcoming events');
    expect(events.first.rawSourceKey, startsWith('livetv|'));
    expect(events.first.id, isNotEmpty);
    // ignore: avoid_print
    print(
      'RSS events=${events.length} sample=${events.first.title} '
      '(${events.first.category})',
    );
  }, timeout: const Timeout(Duration(seconds: 45)));

  test('resolveStreams finds a playable m3u8 for one live event', () async {
    final events = await svc.loadEvents();
    // Prefer events the page already flags as live, then recently started.
    final now = DateTime.now();
    final ranked = [
      ...events.where((e) => e.isLive),
      ...events.where((e) {
        if (e.isLive || e.timestampSeconds <= 0) return false;
        final start = DateTime.fromMillisecondsSinceEpoch(
          e.timestampSeconds * 1000,
        );
        return !now.isBefore(start) &&
            now.difference(start) < const Duration(hours: 4);
      }),
    ];
    expect(ranked, isNotEmpty, reason: 'need live or recently started events');

    // Known-good probe first when present (NFL — has tvope codes).
    ranked.sort((a, b) {
      if (a.id == '712717248') return -1;
      if (b.id == '712717248') return 1;
      return 0;
    });

    List<String> found = [];
    var noLinks = 0;
    for (final e in ranked.take(15)) {
      final streams = await svc.resolveStreams(e.rawSourceKey!);
      // ignore: avoid_print
      print('${e.title} (${e.id}) live=${e.isLive} -> ${streams.length} feeds');
      if (streams.isEmpty) noLinks++;
      for (final s in streams) {
        // ignore: avoid_print
        print('  ${s.name} playable=${s.playable} ${s.url}');
        if (s.playable && s.url.contains('.m3u8')) found.add(s.url);
      }
      if (found.isNotEmpty) break;
    }

    // ignore: avoid_print
    print('tried live+recent noLinks=$noLinks playable=${found.length}');
    expect(
      found,
      isNotEmpty,
      reason: 'at least one live event should yield an #EXTM3U URL',
    );
  }, timeout: const Timeout(Duration(seconds: 180)));
}
