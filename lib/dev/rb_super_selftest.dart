/// `/super/` playback self-test (`--dart-define=RB_SUPER_SELFTEST=true`).
///
/// Runs the exact path the player uses — service resolve → `RbLiveProxy.open`
/// → fetch one decoded segment through `127.0.0.1` — without touching the UI,
/// so it can be read from logcat / `app_flutter/tmovies.log` on a device whose
/// only reliable channel is the log.
///
///     flutter build apk --debug --target-platform android-arm64 \
///       --dart-define=RB_SUPER_SELFTEST=true --dart-define=LOG_TO_FILE=true
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../services/sports/rblive_crypto.dart';
import '../services/sports/rblive_proto.dart';
import '../services/sports/rblive_proxy.dart';
import '../services/sports/rblive_service.dart';
import '../shared/logger.dart';

Future<void> runRbSuperSelfTest() async {
  await Future<void>.delayed(const Duration(seconds: 3));
  log('RB SELFTEST start');
  final svc = RbLiveService();
  final fetch = DioRbFetcher().call;
  final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  try {
    final matches = await svc.loadLiveMatches();
    final live = matches
        .where((m) => m.isLive && now - m.timestampSeconds < 150 * 60)
        .toList();
    log('RB SELFTEST live=${live.length} of ${matches.length}');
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
        log('RB SELFTEST feed=$url sessionLength=${detail.session.length}');
        if (detail.session.isEmpty) continue;

        // 1. the probe the sheet now runs
        final reason = await probeSuperFeed(url, detail.session,
            userAgent: svc.userAgent);
        log('RB SELFTEST probe=${reason ?? "PLAYABLE"}');

        // 2. the proxy the player runs
        final proxy = RbLiveProxy(
            session: detail.session, userAgent: svc.userAgent);
        final local = await proxy.open(url);
        log('RB SELFTEST proxy=${local ?? "FAILED"} front=${proxy.activeFront}');
        if (local != null) {
          final pl = await _get(local.toString());
          log('RB SELFTEST localPlaylist=${pl.status} '
              'type=${pl.type} bytes=${pl.bytes}');
          final entry = pl.body
              .split('\n')
              .map((l) => l.trim())
              .firstWhere((l) => l.isNotEmpty && !l.startsWith('#'),
                  orElse: () => '');
          if (entry.isNotEmpty) {
            final seg = await _get(local.resolve(entry).toString());
            log('RB SELFTEST localSegment=${seg.status} '
                'type=${seg.type} bytes=${seg.bytes}');
            if (seg.status == 200 && seg.bytes > 1000) {
              log('RB SELFTEST *** MEDIA OK ***');
            }
          }
          await proxy.stop();
        }
        return;
      }
    }
    log('RB SELFTEST no live /super/ feed found');
  } catch (e, st) {
    log('RB SELFTEST failed: $e');
    debugPrint('$st');
  }
}

class _Res {
  const _Res(this.status, this.type, this.bytes, this.body);
  final int status;
  final String type;
  final int bytes;
  final String body;
}

Future<_Res> _get(String url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  try {
    final req = await client.getUrl(Uri.parse(url));
    final res = await req.close().timeout(const Duration(seconds: 20));
    final buf = BytesBuilder(copy: false);
    var total = 0;
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      total += chunk.length;
      if (total < 65536) buf.add(chunk);
      if (total > 8 * 1024 * 1024) break;
    }
    return _Res(res.statusCode, res.headers.contentType?.mimeType ?? '', total,
        String.fromCharCodes(buf.takeBytes()));
  } finally {
    client.close(force: true);
  }
}
