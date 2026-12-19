// Manual: `flutter test test/live_rb_front.dart -r expanded`
//
// The last hop: the app never talks to `3xstm2.one` for `/super/` feeds. It
// signs the URL and sends it to a Cloudflare front with a fixed path prefix:
//
//   https://<front>/token-<AES token>a/cfall/s2001/v3b/<app blob>/super/3x_<id>.m3u8
//
// `<front>` and the blob were captured from RBTV+'s own caches on the phone
// (streamCache + NetworkHelper-REQ-CACHE). The token binds `<uuid>-<ip>-<epoch>
// asid<id>`, so it must be minted here, for this IP, right before playback.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';
import 'package:tmovies_flutter/services/sports/rblive_sign.dart';

const String front = 'fhlsport550.tbak163cluk.xyz';
const String prefix = '/cfall/s2001/v3b/33624q9snUE0pQbiY3EmAmphZ3umqT0lYz9hMD%3D%3D';

Future<String> get(String url, Map<String, String> headers) async {
  final c = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..badCertificateCallback = (_, __, ___) => true;
  try {
    final req = await c.getUrl(Uri.parse(url));
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(const Duration(seconds: 20));
    final buf = StringBuffer();
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      buf.write(String.fromCharCodes(chunk));
      if (buf.length > 300) break;
    }
    final body = buf.toString();
    return '${res.statusCode} ct=${res.headers.contentType?.mimeType} '
        '${body.contains('#EXTM3U') ? "EXTM3U" : body.replaceAll(RegExp(r"\s+"), " ").substring(0, body.length.clamp(0, 70))}';
  } catch (e) {
    return 'ERR $e';
  } finally {
    c.close(force: true);
  }
}

void main() {
  test('signed /super/ feed through the Cloudflare front', () async {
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
        final session = detail.session;
        if (session.isEmpty) continue;
        final token = encodeStreamTokenA(session);
        final rel = url.substring(url.indexOf('/super/'));
        final viaFront = 'https://$front/token-$token$prefix$rel';
        // ignore: avoid_print
        print('feed $url\n session ${decodeStreamToken(token)}\n signed $viaFront');
        final res = await get(viaFront, svc.playHeaders(session));
        // ignore: avoid_print
        print('   FRONT -> $res');
        if (res.startsWith('200') && res.contains('EXTM3U')) {
          // ignore: avoid_print
          print('*** /super/ PLAYS THROUGH THE FRONT ***');
          return;
        }
        // Also try the front without signing, to isolate what the token does.
        final plainFront = 'https://$front$prefix$rel';
        // ignore: avoid_print
        print('   front unsigned -> ${await get(plainFront, svc.playHeaders(session))}');
        return;
      }
    }
    // ignore: avoid_print
    print('no live /super/ feed found this pass');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
