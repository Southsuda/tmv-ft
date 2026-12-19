// Manual: `flutter test test/live_rb_scan.dart -r expanded`
// Paced scan for an in-play match whose feeds are ALL `/super/` addresses —
// the only kind where "it plays" in RBTV+ proves the /super/ source works.
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

void main() {
  test('scan for in-play /super/ feeds', () async {
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive)
        .where((m) => now - m.timestampSeconds < 120 * 60 && now > m.timestampSeconds - 60)
        .toList();
    // ignore: avoid_print
    print('in-play candidates: ${live.length} of ${matches.length}');
    for (final m in live.take(24)) {
      final raw = m.rawSourceKey!.split('|');
      final matchId = int.parse(raw[1]);
      final sportType = int.parse(raw[2]);
      final det = await fetch(
        '${RbLiveService.hosts.first}/sfverx/api/match/detail?matchId=$matchId'
        '&language=0&sportType=$sportType&stream=true',
        headers: svc.apiHeaders,
      );
      await Future<void>.delayed(const Duration(milliseconds: 2200));
      final feeds = RbStream.listFromData(RbEnvelope.decode(det.body).data);
      if (feeds.isEmpty) continue;
      final urls = <String>[];
      for (final feed in feeds.take(5)) {
        final r = await fetch(
          '${RbLiveService.hosts.first}/api/stream/detail?matchId=$matchId'
          '&sportType=$sportType&streamId=${feed.id}&siteType=${feed.siteType}'
          '&digit=snd&withOriginal=true',
          headers: svc.apiHeaders,
        );
        await Future<void>.delayed(const Duration(milliseconds: 1800));
        var url = '';
        for (final block in pbMessages(pbDecode(RbEnvelope.decode(r.body).data), 2)) {
          final s = RbStream.fromFields(block);
          if (s != null && s.cipherUrl.isNotEmpty) url = decodeStreamUrl(s.cipherUrl);
        }
        if (url.isEmpty) url = decodeStreamUrl(feed.cipherUrl);
        urls.add('${feed.name}=$url');
      }
      // ignore: avoid_print
      final superCount = urls.where((u) => u.contains('/super/')).length;
      // ignore: avoid_print
      print('${m.id} "${m.title}" feeds=${urls.length} super=$superCount '
          'start=${m.timestampSeconds}');
      if (superCount > 0) {
        // ignore: avoid_print
        print('   ${urls.join('\n   ')}');
      }
      if (urls.isNotEmpty && superCount == urls.length) {
        // ignore: avoid_print
        print('>>> ALL-SUPER MATCH: ${m.id} "${m.title}"');
        break;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 6)));
}
