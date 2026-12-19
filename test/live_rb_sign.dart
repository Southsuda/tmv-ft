// Manual: `flutter test test/live_rb_sign.dart -r expanded`
//
// Proves the `/super/` story end to end: fetch a live feed, take the
// `rb-session` response header, sign the playlist URL the way RBTV+ does
// (`UrlTools.signPlayUrl`), and compare the signed vs unsigned fetch.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';
import 'package:tmovies_flutter/services/sports/rblive_sign.dart';

Future<String> get(String url, Map<String, String> headers) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await c.getUrl(Uri.parse(url));
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(const Duration(seconds: 15));
    var head = '';
    final buf = StringBuffer();
    await for (final chunk in res.timeout(const Duration(seconds: 15))) {
      buf.write(String.fromCharCodes(chunk));
      if (buf.length > 400) break;
    }
    head = buf.toString();
    return '${res.statusCode} ${res.headers.contentType?.mimeType} '
        '${head.contains('#EXTM3U') ? "EXTM3U" : head.replaceAll("\n", " ").substring(0, head.length.clamp(0, 60))}';
  } catch (e) {
    return 'ERR $e';
  } finally {
    c.close(force: true);
  }
}

void main() {
  test('sign a live /super/ feed and fetch it', () async {
    final svc = RbLiveService();
    final fetch = DioRbFetcher().call;
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive)
        .where((m) => now - m.timestampSeconds < 120 * 60)
        .toList();
    // ignore: avoid_print
    print('live matches: ${live.length}');
    var tried = 0;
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
        var url = detail.stream?.cipherUrl.isNotEmpty == true
            ? decodeStreamUrl(detail.stream!.cipherUrl)
            : decodeStreamUrl(feed.cipherUrl);
        if (url.isEmpty) continue;
        final session = detail.session;
        final signed = signPlayUrl(url, session);
        if (session.isEmpty) {
          // ignore: avoid_print
          print('${m.id} ${feed.name}: NO rb-session header '
              '(headers: ${r.headers.keys.join(",")})');
          continue;
        }
        tried++;
        final unsigned = await get(url, svc.playHeaders(session));
        final ok = await get(signed, svc.playHeaders(session));
        // ignore: avoid_print
        print('${m.id} "${m.title}" ${feed.name}\n'
            '   url      $url\n'
            '   session  ${decodeStreamToken(encodeStreamTokenA(session))}\n'
            '   unsigned $unsigned\n'
            '   SIGNED   $ok');
        if (ok.startsWith('200') && ok.contains('EXTM3U')) {
          // ignore: avoid_print
          print('*** SIGNED URL PLAYS ***');
          return;
        }
        if (tried >= 8) return;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}
