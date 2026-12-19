// Manual: `flutter test test/live_relay_check.dart -r expanded`
// End-to-end check of RbRelayService against the deployed relay API: same
// list call the app makes, then the relay feeds, then a real playlist head.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rb_relay_service.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart'
    show DioRbFetcher;

void main() {
  test('resolves playable relay feeds for a live match', () async {
    final base = RbRelayService.defaultBases.first;
    final fetch = DioRbFetcher().call;

    // 1. the same list call the app/website makes: live matches with feeds
    final listRes = await fetch(
      '$base/matches?sportTypes=1,2,7,14&separate=true'
      '&withFeedsOnly=true&limit=5',
    );
    expect(listRes.ok, isTrue, reason: 'list http ${listRes.status}');
    final list =
        jsonDecode(utf8.decode(listRes.body)) as Map<String, dynamic>;
    final live = (list['live'] as List).cast<Map<String, dynamic>>();
    print('live=${list['liveCount']} upcoming=${list['upcomingCount']}');
    if (live.isEmpty) {
      print('no live matches right now — nothing to resolve');
      return;
    }

    // 2. resolve relay feeds for the first one, exactly as the controller does
    final m = live.first;
    final matchId = (m['matchId'] as num).toInt();
    final sportType = (m['sportType'] as num).toInt();
    print('match $matchId ($sportType): ${m['title']}');

    final feeds = await RbRelayService().fetchFeeds(
      matchId: matchId,
      sportType: sportType,
    );
    print('relay feeds: ${feeds.length}');
    for (final f in feeds.take(8)) {
      print(
        '  ${f.playable ? "OK  " : "DEAD"} ${f.name} '
        '(${f.language ?? "-"}) ${f.url}',
      );
    }
    expect(feeds, isNotEmpty, reason: 'relay returned no feeds');

    // 3. prove a relay playlist is real HLS the native player can consume
    final playable = feeds.where((f) => f.playable).toList();
    expect(playable, isNotEmpty, reason: 'no relay feed answered');
    final head = await fetch(playable.first.url);
    final body = utf8.decode(head.body, allowMalformed: true);
    print(
      'playlist ${playable.first.url}\n'
      '  -> http ${head.status} EXTM3U=${body.contains("#EXTM3U")} '
      'bytes=${head.body.length}',
    );
    expect(head.status, 200);
    expect(body, contains('#EXTM3U'));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
