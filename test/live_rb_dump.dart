// Manual: `flutter test test/live_rb_dump.dart -r expanded`
// Dumps every printable run in a `/super/` stream/detail response — looking for
// the play-site base (`cfl202prol.xyz`, `/cfall/s2001/v3b/`) the app signs onto.
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

void main() {
  test('dump /super/ stream detail payload', () async {
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive && now - m.timestampSeconds < 120 * 60)
        .toList();
    for (final m in live) {
      final raw = m.rawSourceKey!.split('|');
      final matchId = int.parse(raw[1]);
      final sportType = int.parse(raw[2]);
      final det = await fetch(
        '${RbLiveService.hosts.first}/sfverx/api/match/detail?matchId=$matchId'
        '&language=0&sportType=$sportType&stream=true',
        headers: svc.apiHeaders,
      );
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      final feeds = RbStream.listFromData(RbEnvelope.decode(det.body).data);
      for (final feed in feeds.take(6)) {
        final r = await fetch(
          '${RbLiveService.hosts.first}/api/stream/detail?matchId=$matchId'
          '&sportType=$sportType&streamId=${feed.id}&siteType=${feed.siteType}'
          '&digit=snd&withOriginal=true',
          headers: svc.apiHeaders,
        );
        await Future<void>.delayed(const Duration(milliseconds: 1200));
        final detail = RbStreamDetail.decode(r.body, r.headers);
        final url = detail.stream?.cipherUrl.isNotEmpty == true
            ? decodeStreamUrl(detail.stream!.cipherUrl)
            : decodeStreamUrl(feed.cipherUrl);
        // ignore: avoid_print
        print('feed ${feed.id} ${feed.name} -> $url');
        if (!url.contains('/super/')) continue;
        // ignore: avoid_print
        print('=== match $matchId feed ${feed.id} ${feed.name} $url');
        final bytes = r.body;
        final runs = <String>[];
        var cur = <int>[];
        for (final b in bytes) {
          if (b >= 32 && b < 127) {
            cur.add(b);
          } else {
            if (cur.length >= 6) runs.add(String.fromCharCodes(cur));
            cur = [];
          }
        }
        if (cur.length >= 6) runs.add(String.fromCharCodes(cur));
        for (final s in runs) {
          final dec = decodeStreamUrl(s);
          // ignore: avoid_print
          print('   [${dec.contains('http') ? dec : s}]');
        }
        return;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
