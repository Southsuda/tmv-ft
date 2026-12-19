// Manual: `flutter test test/live_rb_proxy.dart -r expanded`
// End-to-end through the local proxy: real feed -> local playlist -> local
// segment. This is exactly what the player will do.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proxy.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

Future<List<dynamic>> get(String url, {int cap = 3000, bool binary = false}) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await c.getUrl(Uri.parse(url));
    final res = await req.close().timeout(const Duration(seconds: 20));
    final builder = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      total += chunk.length;
      if (!binary) builder.add(chunk);
      if (builder.length > cap) break;
    }
    return [res.statusCode, res.headers.contentType?.mimeType, total,
            binary ? '' : String.fromCharCodes(builder.takeBytes())];
  } finally {
    c.close(force: true);
  }
}

void main() {
  test('proxy serves a /super/ playlist and a real segment', () async {
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive && now - m.timestampSeconds < 150 * 60)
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
        if (!url.contains('/super/')) continue;
        if (detail.session.isEmpty) continue;

        final proxy = RbLiveProxy(session: detail.session, userAgent: svc.userAgent);
        final local = await proxy.open(url);
        // ignore: avoid_print
        print('PROXY -> $local (front ${proxy.activeFront})');
        if (local == null) {
          await proxy.stop();
          return;
        }
        final pl = await get(local.toString());
        // ignore: avoid_print
        print('LOCAL PLAYLIST -> ${pl[0]} ${pl[1]} ${pl[2]}B');
        final body = pl[3] as String;
        final entry = body
            .split('\n')
            .map((l) => l.trim())
            .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'), orElse: () => '');
        // ignore: avoid_print
        print('LOCAL ENTRY -> $entry');
        if (entry.isNotEmpty) {
          final seg = await get(local.resolve(entry).toString(), binary: true);
          // ignore: avoid_print
          print('LOCAL SEGMENT -> ${seg[0]} ${seg[1]} ${seg[2]}B');
          if (seg[0] == 200 && (seg[2] as int) > 1000) {
            // ignore: avoid_print
            print('*** PROXY DELIVERS MEDIA ***');
          }
        }
        await proxy.stop();
        return;
      }
    }
    // ignore: avoid_print
    print('no live /super/ feed found this pass');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
