// Manual: `flutter test test/live_rb_digits.dart -r expanded`
// For one /super/ feed, ask `/api/stream/detail` with every `digit` and
// `withOriginal` combination and print the resulting address + its probe.
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

void main() {
  test('digit variants for a /super/ feed', () async {
    const matchId = 2254852;
    const sportType = 14;
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final det = await fetch(
      '${RbLiveService.hosts.first}/sfverx/api/match/detail?matchId=$matchId'
      '&language=0&sportType=$sportType&stream=true',
      headers: svc.apiHeaders,
    );
    final feeds = RbStream.listFromData(RbEnvelope.decode(det.body).data);
    for (final f in feeds) {
      // ignore: avoid_print
      print('feed ${f.id} "${f.name}" siteType=${f.siteType} cipher=${f.cipherUrl.length}B');
    }
    final target = feeds.firstWhere((f) => f.name.toUpperCase().contains('TUV'),
        orElse: () => feeds.last);
    for (final digit in ['snd', 'trd', 'foth', 'fith', 'seth', 'eith', 'nith']) {
      for (final original in ['true', 'false']) {
        final r = await fetch(
          '${RbLiveService.hosts.first}/api/stream/detail?matchId=$matchId'
          '&sportType=$sportType&streamId=${target.id}&siteType=${target.siteType}'
          '&digit=$digit&withOriginal=$original',
          headers: svc.apiHeaders,
        );
        var url = '';
        for (final block in pbMessages(pbDecode(RbEnvelope.decode(r.body).data), 2)) {
          final s = RbStream.fromFields(block);
          if (s != null && s.cipherUrl.isNotEmpty) url = decodeStreamUrl(s.cipherUrl);
        }
        String verdict = '-';
        if (url.isNotEmpty) {
          final p = await fetch(url, headers: svc.playHeaders(r.headers['rb-session'] ?? ''));
          verdict = '${p.status}';
        }
        // ignore: avoid_print
        print('digit=$digit original=$original http=${r.status} url=$url -> $verdict');
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
