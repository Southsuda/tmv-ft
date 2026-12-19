import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/features/sports/sports_controller.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/rb_relay_service.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart'
    show RbFetch, RbHttpResponse;

import 'rblive_fixtures.dart';

void main() {
  const base = 'https://embed.tush.my.id';
  const playlist = '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n';

  /// The payload shape `GET /matches/:id/streams` really returns (verified
  /// against the deployed API): per-kind lists plus counts, `relayUrl` only on
  /// feeds the server managed to sign.
  Uint8List streamsPayload() => utf8.encode(
    jsonEncode({
      'matchId': 4497510,
      'sportType': 1,
      'count': 4,
      'counts': {'hedy': 2, 'super': 1, 'hls': 1},
      'superCount': 1,
      'hedyCount': 2,
      'hlsCount': 1,
      'super': [
        {
          'streamId': 1012210,
          'name': 'TV VN',
          'kind': 'super',
          'relayUrl': '$base/relay/super/4497510/1012210/index.m3u8',
        },
      ],
      'hedy': [
        {
          'streamId': 1010797,
          'name': '1X EN',
          'kind': 'hedy',
          'relayUrl':
              '$base/relay/hedy/4497510/1010797/index.m3u8?sportType=1',
        },
        {
          'streamId': 1011796,
          'name': 'TD Arabic',
          'kind': 'hedy',
          'relayUrl':
              '$base/relay/hedy/4497510/1011796/index.m3u8?sportType=1',
        },
        {'streamId': 1011797, 'name': 'unsigned', 'kind': 'hedy'},
      ],
      'hls': [
        {
          'streamId': 5,
          'name': 'M+ LALIGA',
          'kind': 'hls',
          'url': 'https://cdn.example/live/index.m3u8',
        },
      ],
      'feeds': <Object>[],
    }),
  );

  /// Routes for a fully answering deployment: list + every relay playlist.
  RbFetch workingFetch({List<String>? calls, Set<String> downHosts = const {}}) =>
      routeFetch({
        '$base/matches/4497510/streams': () => ok(streamsPayload()),
        '$base/relay/hedy/4497510/1010797/': () =>
            ok(utf8.encode(playlist)),
        '$base/relay/hedy/4497510/1011796/': () =>
            RbHttpResponse(status: 404, body: Uint8List(0)),
        '$base/relay/super/4497510/1012210/': () =>
            ok(utf8.encode(playlist)),
        'https://cdn.example/live/index.m3u8': () =>
            ok(utf8.encode(playlist)),
      }, calls: calls, downHosts: downHosts);

  group('isRelayFeed', () {
    test('matches our relay paths only', () {
      expect(isRelayFeed('$base/relay/hedy/4497510/1010797/index.m3u8'), isTrue);
      expect(isRelayFeed('$base/relay/super/4497510/1012210/index.m3u8'), isTrue);
      // RB's own CDN: must keep routing to the web player / signed proxy.
      expect(isRelayFeed('https://play.10xstm2.top/hedy/./index.m3u8'), isFalse);
      expect(isRelayFeed('https://fhlsport550.example/super/abc/index.m3u8'), isFalse);
      expect(isRelayFeed('http://a/1.m3u8'), isFalse);
    });
  });

  group('needsRbWebPlayer', () {
    test('flags RB CDN hedy feeds and their hosts, never the relay copy', () {
      expect(needsRbWebPlayer('https://play.10xstm2.top/hedy/./index.m3u8'), isTrue);
      expect(needsRbWebPlayer('https://rbtv77.example/x/index.m3u8'), isTrue);
      expect(needsRbWebPlayer('https://rblive.cdn/x.m3u8'), isTrue);
      // The same stream served by our relay plays natively.
      expect(
        needsRbWebPlayer('$base/relay/hedy/4497510/1010797/index.m3u8'),
        isFalse,
      );
      // Unrelated feeds are untouched.
      expect(needsRbWebPlayer('https://front.example/super/3x_1.m3u8'), isFalse);
      expect(needsRbWebPlayer('http://a/1.m3u8'), isFalse);
    });
  });

  group('RbRelayService.fetchFeeds', () {
    test('returns hedy, super then hls with languages and match ids', () async {
      final service = RbRelayService(fetch: workingFetch());
      final feeds = await service.fetchFeeds(matchId: 4497510, sportType: 1);

      expect(
        feeds.map((f) => f.name),
        ['1X EN', 'TD Arabic', 'TV VN', 'M+ LALIGA'],
      );
      expect(feeds.first.url, contains('/relay/hedy/'));
      expect(feeds[2].url, contains('/relay/super/'));
      expect(feeds.last.url, 'https://cdn.example/live/index.m3u8');
      expect(feeds.first.language, 'English');
      expect(feeds[1].language, 'Arabic');
      expect(feeds[2].language, 'Vietnamese');
      expect(feeds.last.language, isNull);
      expect(feeds.every((f) => f.matchId == 4497510), isTrue);
      expect(feeds.every((f) => f.sportType == 1), isTrue);
    });

    test('skips feeds the relay did not sign', () async {
      final service = RbRelayService(fetch: workingFetch());
      final feeds = await service.fetchFeeds(matchId: 4497510, sportType: 1);
      expect(feeds.map((f) => f.name), isNot(contains('unsigned')));
    });

    test('keeps a feed whose playlist does not answer, with the reason', () async {
      final service = RbRelayService(fetch: workingFetch());
      final feeds = await service.fetchFeeds(matchId: 4497510, sportType: 1);

      final dead = feeds.singleWhere((f) => f.name == 'TD Arabic');
      expect(dead.playable, isFalse);
      expect(dead.note, 'relay http 404');
      expect(dead.url, isNotEmpty); // still listed, the sheet can explain it

      final alive = feeds.singleWhere((f) => f.name == '1X EN');
      expect(alive.playable, isTrue);
      expect(alive.note, isNull);
    });

    test('falls back to the next base when the first is down', () async {
      final calls = <String>[];
      final service = RbRelayService(
        fetch: workingFetch(
          calls: calls,
          downHosts: {'https://tunnel-down.example'},
        ),
        bases: ['https://tunnel-down.example', base],
      );

      final feeds = await service.fetchFeeds(matchId: 4497510, sportType: 1);
      expect(feeds, isNotEmpty);
      expect(calls.first, startsWith('https://tunnel-down.example/matches/'));
      expect(calls.any((u) => u.startsWith('$base/matches/')), isTrue);
    });

    test('returns nothing when every base fails', () async {
      final service = RbRelayService(
        fetch: workingFetch(downHosts: {base}),
        bases: [base],
      );
      expect(
        await service.fetchFeeds(matchId: 4497510, sportType: 1),
        isEmpty,
      );
    });

    test('returns nothing on an undecodable payload', () async {
      final service = RbRelayService(
        fetch: routeFetch({
          '$base/matches/1/streams': () => ok(utf8.encode('<html>oops</html>')),
        }),
        bases: [base],
      );
      expect(await service.fetchFeeds(matchId: 1, sportType: 1), isEmpty);
    });

    test('caps the feed count at maxFeeds', () async {
      final service = RbRelayService(fetch: workingFetch());
      final feeds = await service.fetchFeeds(
        matchId: 4497510,
        sportType: 1,
        maxFeeds: 2,
      );
      expect(feeds, hasLength(2));
      expect(feeds.map((f) => f.name), ['1X EN', 'TD Arabic']);
    });
  });

  group('mergeRbFeeds', () {
    const relay = SportStreamSource(
      name: '1X EN',
      url: 'https://embed.tush.my.id/relay/hedy/1/2/index.m3u8',
      matchId: 1,
      sportType: 1,
    );
    // RB's own CDN hedy feed: only playable through their web player, which
    // is no longer an offered route.
    const hedyDirect = SportStreamSource(
      name: '1X EN',
      url: 'https://play.example/hedy/./index.m3u8',
      matchId: 1,
      sportType: 1,
    );
    const superDirect = SportStreamSource(
      name: 'TV VN',
      url: 'https://front.example/super/3x_123.m3u8',
      matchId: 1,
      sportType: 1,
    );
    const hlsDirect = SportStreamSource(
      name: 'M+ LALIGA',
      url: 'https://cdn.example/live/index.m3u8',
      matchId: 1,
      sportType: 1,
    );

    test('puts relay feeds first so the native path is the default', () {
      final merged = mergeRbFeeds(
        const [relay],
        const [superDirect, hlsDirect],
      );
      expect(
        merged.map((f) => f.url),
        [relay.url, superDirect.url, hlsDirect.url],
      );
    });

    test('drops direct hedy feeds: the web-player route is not offered', () {
      // A raw `/hedy/` CDN feed never reaches the sheet, even when the relay
      // has its own copy of the same stream.
      expect(
        mergeRbFeeds(const [relay], const [hedyDirect]).map((f) => f.url),
        [relay.url],
      );
      // With no relay copy there is nothing to offer for that stream.
      expect(mergeRbFeeds(const [], const [hedyDirect]), isEmpty);
      // The `rblive`/`rbtv` hosts are the same web-player route.
      expect(
        mergeRbFeeds(const [], const [
          SportStreamSource(name: 'x', url: 'https://rbtv77.example/a.m3u8'),
          SportStreamSource(name: 'y', url: 'https://rblive.cdn/x.m3u8'),
        ]),
        isEmpty,
      );
      // The relay's own `/relay/hedy/…` copy is plain HLS and survives.
      expect(mergeRbFeeds(const [], const [relay]), [relay]);
    });

    test('collapses the same URL offered by both resolvers', () {
      final merged = mergeRbFeeds(const [relay], const [relay, hlsDirect]);
      expect(merged.map((f) => f.url), [relay.url, hlsDirect.url]);
    });

    test('drops empty urls and survives an empty relay list', () {
      const broken = SportStreamSource(name: 'broken', url: '');
      expect(mergeRbFeeds(const [], const [hlsDirect]), [hlsDirect]);
      expect(mergeRbFeeds(const [broken], const [hlsDirect]), [hlsDirect]);
      expect(mergeRbFeeds(const [], const []), isEmpty);
    });
  });
}
