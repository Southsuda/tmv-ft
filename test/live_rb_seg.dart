// Manual: `flutter test test/live_rb_seg.dart -r expanded`
// Follows the signed /super/ playlist down to a real segment — the only proof
// that the feed is watchable rather than merely listable.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';
import 'package:tmovies_flutter/services/sports/rblive_csl.dart';
import 'package:tmovies_flutter/services/sports/rblive_sign.dart';

const String front = 'fhlsport550.tbak163cluk.xyz';
const String prefix = '/cfall/s2001/v3b/33624q9snUE0pQbiY3EmAmphZ3umqT0lYz9hMD%3D%3D';

class Res {
  Res(this.status, this.ctype, this.body);
  final int status;
  final String ctype;
  final String body;
}

Future<Res> get(String url, Map<String, String> headers, {int cap = 400}) async {
  final c = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await c.getUrl(Uri.parse(url));
    headers.forEach(req.headers.set);
    final res = await req.close().timeout(const Duration(seconds: 20));
    final buf = StringBuffer();
    var n = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      n += chunk.length;
      buf.write(String.fromCharCodes(chunk));
      if (buf.length > cap) break;
    }
    return Res(res.statusCode, res.headers.contentType?.mimeType ?? '', '$n|$buf');
  } catch (e) {
    return Res(0, 'err', '$e');
  } finally {
    c.close(force: true);
  }
}

void main() {
  test('signed /super/ playlist reaches a playable segment', () async {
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
        final signed = 'https://$front/token-$token$prefix$rel';
        final pl = await get(signed, svc.playHeaders(session), cap: 4000);
        final body = pl.body.split('|').skip(1).join('|');
        // ignore: avoid_print
        print('PLAYLIST ${pl.status} ${pl.ctype} bytes=${pl.body.split('|').first}');
        // ignore: avoid_print
        print(body.split('\n').take(14).join('\n'));
        final uris = body
            .split('\n')
            .map((l) => l.trim())
            .where((l) => l.isNotEmpty && !l.startsWith('#'))
            .toList();
        if (uris.isEmpty) return;
        final first = uris.first;
        final csl = cslTargetFrom(first);
        final target = csl?.url ??
            (first.startsWith('http') ? first : Uri.parse(signed).resolve(first).toString());
        // ignore: avoid_print
        print('CSL -> ${csl ?? "none"}');
        // ignore: avoid_print
        print('SEG TARGET -> $target');
        const playerOrigin = 'https://teagan01bp.mvksstick9uq6cprotection.cfd';
        final cslHeaders = {
          'User-Agent': svc.userAgent,
          'Origin': playerOrigin,
          'Referer': '$playerOrigin/',
          'Accept': '*/*',
        };
        // ignore: avoid_print
        print('CSL headers -> $cslHeaders');
        final variants = <String, String>{
          'csl+playerHeaders': target,
          'csl+token+playerHeaders': csl == null
              ? ''
              : 'https://${csl.host}/token-$token${csl.path}',
        };
        final hdrs = <String, Map<String, String>>{
          'csl+playerHeaders': cslHeaders,
          'csl+token+playerHeaders': cslHeaders,
        };
        for (final k in variants.keys) {
          if (variants[k]!.isEmpty) continue;
          final seg = await get(variants[k]!, hdrs[k]!, cap: 120);
          final bytes = seg.body.split('|').first;
          final tail = seg.body.split('|').skip(1).join('|');
          // ignore: avoid_print
          print('$k -> ${seg.status} ${seg.ctype} $bytes bytes ${tail.replaceAll(RegExp(r"\s+"), " ").substring(0, tail.length.clamp(0, 50))}');
        }
        return;
      }
    }
    // ignore: avoid_print
    print('no live /super/ feed found this pass');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
