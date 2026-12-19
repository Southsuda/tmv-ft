/// Live check that the sports catalogue hands the player a usable URL.
///
/// `flutter test test/live_sports_probe_test.dart --dart-define=LIVE_SPORTS=true`
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/sports_service.dart';

void main() {
  test('streamfree catalogue carries embeds', () async {
    const enabled = bool.fromEnvironment('LIVE_SPORTS');
    if (!enabled) {
      // ignore: avoid_print
      print('skipped');
      return;
    }
    final events = await SportsService().loadStreamedMatches();
    final withStreams = events.where((e) => e.streams.isNotEmpty).toList();
    // ignore: avoid_print
    print('events=${events.length} withStreams=${withStreams.length}');
    for (final e in withStreams.take(3)) {
      // ignore: avoid_print
      print('  ${e.title} -> ${e.streams.first.url}');
    }
    expect(events, isNotEmpty);
    expect(withStreams, isNotEmpty,
        reason: 'every event must carry the iframe the API returns');
  }, timeout: const Timeout(Duration(minutes: 3)));
}
