// Manual: `flutter test test/live_hedy_find.dart -r expanded`
// Finds an in-play match whose feed is a `/hedy/` address and prints the
// web-player page URL on the new mirror (fctv33go.quest).
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

void main() {
  test('find a live /hedy/ feed + player page', () async {
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive)
        .where(
          (m) =>
              now - m.timestampSeconds < 150 * 60 &&
              now > m.timestampSeconds - 120,
        )
        .toList();
    // ignore: avoid_print
    print('in-play candidates: ${live.length} of ${matches.length}');

    for (final m in live.take(20)) {
      final raw = m.rawSourceKey!.split('|');
      final matchId = int.parse(raw[1]);
      final sportType = int.parse(raw[2]);
      final det = await fetch(
        '${RbLiveService.hosts.first}/sfverx/api/match/detail?matchId=$matchId'
        '&language=0&sportType=$sportType&stream=true',
        headers: svc.apiHeaders,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2000));
      final feeds = RbStream.listFromData(RbEnvelope.decode(det.body).data);
      if (feeds.isEmpty) continue;
      for (final feed in feeds.take(3)) {
        final r = await fetch(
          '${RbLiveService.hosts.first}/api/stream/detail?matchId=$matchId'
          '&sportType=$sportType&streamId=${feed.id}&siteType=${feed.siteType}'
          '&digit=snd&withOriginal=true',
          headers: svc.apiHeaders,
        );
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        var url = '';
        for (final block
            in pbMessages(pbDecode(RbEnvelope.decode(r.body).data), 2)) {
          final s = RbStream.fromFields(block);
          if (s != null && s.cipherUrl.isNotEmpty) {
            url = decodeStreamUrl(s.cipherUrl);
          }
        }
        if (url.isEmpty) url = decodeStreamUrl(feed.cipherUrl);
        // ignore: avoid_print
        print('${m.id} "${m.title}" sport=$sportType ${feed.name} -> $url');
        if (url.contains('/hedy/')) {
          // Real mirror URL pattern (verified): {league}-match-{id}/{title}.html
          String slug(String v) => v
              .toLowerCase()
              .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
              .replaceAll(RegExp(r'^-+|-+$'), '');
          const sportSlugs = {
            1: 'football',
            2: 'basketball',
            3: 'tennis',
            7: 'motorsport',
            13: 'volleyball',
            14: 'fighting',
          };
          final page =
              'https://www.fctv33go.quest/id/'
              '${sportSlugs[sportType] ?? 'others'}/'
              '${slug(m.league)}-match-$matchId/'
              '${slug(m.title)}.html';
          // ignore: avoid_print
          print('>>> HEDY MATCH ${m.id} "${m.title}"');
          // ignore: avoid_print
          print('>>> FEED: $url');
          // ignore: avoid_print
          print('>>> PAGE: $page');
          return;
        }
      }
    }
    // ignore: avoid_print
    print('no /hedy/ feed found in this scan');
  }, timeout: const Timeout(Duration(minutes: 6)));
}
