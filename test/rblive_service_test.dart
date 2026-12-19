import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/rblive_proto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

import 'rblive_fixtures.dart';

void main() {
  group('buildRbUserAgent', () {
    test('matches the format the API accepts', () {
      expect(
        buildRbUserAgent(),
        'rbapp/--dg-snd-app-30323/3.0.323/android_35_15/'
        'google_Pixel_8_arm64-v8a/Asia_Kuala_Lumpur/en',
      );
    });

    test('is parameterised for device-facing values', () {
      final ua = buildRbUserAgent(brand: 'OnePlus', model: 'CPH2747', abi: 'arm64-v8a');
      expect(ua, contains('OnePlus_CPH2747_arm64-v8a'));
      expect(ua, startsWith('rbapp/--dg-snd-app-'));
    });
  });

  group('languageFromName', () {
    test('reads the tag out of real feed names', () {
      expect(languageFromName('1X EN'), 'English');
      expect(languageFromName('TV VN'), 'Vietnamese');
      expect(languageFromName('DZ IT'), 'Italian');
      expect(languageFromName('DZ FR'), 'French');
      expect(languageFromName('TD Arabic'), 'Arabic');
      expect(languageFromName('M+ LALIGA'), isNull);
    });
  });

  group('loadLiveMatches', () {
    test('parses and orders live feeds before upcoming fixtures', () async {
      final now = DateTime.now().millisecondsSinceEpoch;
      final body = envelope([
        ...pbRaw(1, matchBlock(id: 1, sportType: 1, startMs: now + 3600000, title: 'Later FC vs Soon FC')),
        ...pbRaw(1, matchBlock(id: 2, sportType: 1, startMs: now - 600000, title: 'Live FC vs Now FC', league: 'Test League')),
        ...pbRaw(1, matchBlock(id: 3, sportType: 1, startMs: now - 300000, title: 'No Feed vs Pending', status: 10000)),
      ]);

      final service = RbLiveService(
        fetch: routeFetch({'https://apis-data10.tcllu137fien.ru/sfverx/api/match/live': () => ok(body)}),
      );
      final events = await service.loadLiveMatches(sportTypes: {1});

      expect(events.map((e) => e.id), ['2', '1', '3']);
      final live = events.first;
      expect(live.isLive, isTrue);
      expect(live.title, 'Live FC vs Now FC');
      expect(live.league, 'Test League');
      expect(live.category, 'football');
      expect(live.rawSourceKey, 'rb|2|1');
      expect(events[1].isLive, isFalse);
      expect(events.last.feedsPending, isTrue);
    });

    test('team blocks become home/away names', () async {
      final body = envelope([
        ...pbRaw(
          1,
          matchBlock(
            id: 7,
            sportType: 2,
            startMs: 0,
            title: 'Lakers vs Celtics',
            homeTeam: 'Lakers',
            awayTeam: 'Celtics',
          ),
        ),
      ]);
      final service = RbLiveService(
        fetch: routeFetch({'https://apis-data10.tcllu137fien.ru/': () => ok(body)}),
      );
      final events = await service.loadLiveMatches(sportTypes: {2});
      expect(events.single.homeTeam, 'Lakers');
      expect(events.single.awayTeam, 'Celtics');
      expect(events.single.category, 'basketball');
    });

    test('falls back to the next host when the first is down', () async {
      final calls = <String>[];
      final body = envelope([...pbRaw(1, matchBlock(id: 9, sportType: 1, startMs: 0, title: 'A vs B'))]);
      final service = RbLiveService(
        fetch: routeFetch(
          {'https://apis-data11.tcllu137fien.ru/': () => ok(body)},
          calls: calls,
          downHosts: {'https://apis-data10.tcllu137fien.ru'},
        ),
      );

      final events = await service.loadLiveMatches(sportTypes: {1});
      expect(events, hasLength(1));
      expect(calls.first, startsWith('https://apis-data10'));
      expect(calls.any((u) => u.startsWith('https://apis-data11')), isTrue);
    });

    test('a dead provider yields an empty list, never an exception', () async {
      final service = RbLiveService(
        fetch: routeFetch(
          const {},
          downHosts: {
            'https://apis-data10',
            'https://apis-data11',
            'https://apis-data9',
          },
        ),
      );
      expect(await service.loadLiveMatches(sportTypes: {1}), isEmpty);
    });

    test('unparseable bodies are ignored', () async {
      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10': () => ok(Uint8List.fromList([0xFF, 0xFF, 0xFF])),
        }),
      );
      expect(await service.loadLiveMatches(sportTypes: {1}), isEmpty);
    });
  });

  group('resolveStreams', () {
    test('probes every feed, keeps the playable one first, explains the rest', () async {
      final detail = matchDetail(
        matchId: 4433208,
        sportType: 1,
        feeds: const [
          (id: 891563, name: '1X EN', siteType: 2001),
          (id: 893121, name: 'TyR', siteType: 2001),
        ],
      );

      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10.tcllu137fien.ru/sfverx/api/match/detail': () => ok(detail),
          'https://apis-data10.tcllu137fien.ru/api/stream/detail?matchId=4433208&sportType=1&streamId=891563': () => ok(
                streamDetail(streamId: 891563, name: '1X EN', url: 'http://sg-tsv7.3xstm2.one/super/3x_891563.m3u8'),
                headers: const {'rb-session': 'sess-a'},
              ),
          'https://apis-data10.tcllu137fien.ru/api/stream/detail?matchId=4433208&sportType=1&streamId=893121': () => ok(
                streamDetail(streamId: 893121, name: 'TyR', url: 'http://play.10xstm2.top/hedy/sx_893121/index.m3u8'),
                headers: const {'rb-session': 'sess-b'},
              ),
          // The CDN answers for TyR only — the real 403/200 split observed live.
          'http://play.10xstm2.top/hedy/sx_893121/index.m3u8': () => ok(_playlist),
          'http://play.10xstm2.top/hedy/sx_893121/seg1.ts': () => ok(Uint8List(0)),
          'http://sg-tsv7.3xstm2.one/': () => RbHttpResponse(status: 403, body: _empty403),
        }),
      );

      final sources = await service.resolveStreams(matchId: 4433208, sportType: 1);

      expect(sources, hasLength(2));
      expect(sources.first.name, 'TyR');
      expect(sources.first.playable, isTrue);
      expect(sources.first.url, 'http://play.10xstm2.top/hedy/sx_893121/index.m3u8');
      expect(sources.first.headers?['rb-session'], 'sess-b');
      expect(sources.first.headers?['Origin'], 'https://www.rbtv77.com');

      final dead = sources.last;
      expect(dead.name, '1X EN');
      expect(dead.playable, isFalse);
      expect(dead.note, 'host refuses this network (403)');
    });

    test('a playlist that 200s but 401s its segments is not playable', () async {
      // The exact failure observed live on play.10xstm2.top: index.m3u8 answers
      // 200, every .ts answers 401 nginx Basic auth.
      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10.tcllu137fien.ru/sfverx/api/match/detail': () => ok(
                matchDetail(matchId: 9, sportType: 7, feeds: const [(id: 892013, name: 'TyR', siteType: 2001)]),
              ),
          'https://apis-data10.tcllu137fien.ru/api/stream/detail': () => ok(
                streamDetail(streamId: 892013, name: 'TyR', url: 'http://play.10xstm2.top/hedy/sx_892013/index.m3u8'),
              ),
          'http://play.10xstm2.top/hedy/sx_892013/index.m3u8': () => ok(_playlist),
          'http://play.10xstm2.top/hedy/sx_892013/seg1.ts': () =>
              RbHttpResponse(status: 401, body: Uint8List(0)),
        }),
      );

      final sources = await service.resolveStreams(matchId: 9, sportType: 7);
      expect(sources, hasLength(1));
      expect(sources.single.playable, isFalse);
      expect(sources.single.note, 'media needs auth (401)');
    });

    test('a master playlist is followed to a variant before judging', () async {
      final master = Uint8List.fromList(
        utf8.encode('#EXTM3U\n'
            '#EXT-X-STREAM-INF:BANDWIDTH=800000\n'
            'variant.m3u8\n'),
      );
      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10.tcllu137fien.ru/sfverx/api/match/detail': () => ok(
                matchDetail(matchId: 10, sportType: 1, feeds: const [(id: 5, name: 'HD', siteType: 2001)]),
              ),
          'https://apis-data10.tcllu137fien.ru/api/stream/detail': () => ok(
                streamDetail(streamId: 5, name: 'HD', url: 'http://cdn.example/live/index.m3u8'),
              ),
          'http://cdn.example/live/index.m3u8': () => ok(master),
          'http://cdn.example/live/variant.m3u8': () => ok(_playlist),
          'http://cdn.example/live/seg1.ts': () => ok(Uint8List(0)),
        }),
      );

      final sources = await service.resolveStreams(matchId: 10, sportType: 1);
      expect(sources.single.playable, isTrue);
    });

    test('a match with no feeds returns empty (the sheet says pending)', () async {
      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10.tcllu137fien.ru/sfverx/api/match/detail': () => ok(matchDetail(matchId: 5, sportType: 2, feeds: const [])),
        }),
      );
      expect(await service.resolveStreams(matchId: 5, sportType: 2), isEmpty);
    });

    test('feeds whose stream/detail has no URL are dropped', () async {
      final service = RbLiveService(
        fetch: routeFetch({
          'https://apis-data10.tcllu137fien.ru/sfverx/api/match/detail': () => ok(
                matchDetail(matchId: 6, sportType: 1, feeds: const [(id: 1, name: 'X', siteType: 2001)]),
              ),
          'https://apis-data10.tcllu137fien.ru/api/stream/detail': () => ok(envelope([])),
        }),
      );
      expect(await service.resolveStreams(matchId: 6, sportType: 1), isEmpty);
    });
  });

  group('toEventItem', () {
    test('maps sportType to the screen category and keeps the league', () {
      final service = RbLiveService(fetch: routeFetch(const {}));
      final future = DateTime.now().millisecondsSinceEpoch + 3600000;
      final m = RbMatch(id: 11, sportType: 14, startMs: future, title: 'A vs B', league: 'UFC');
      final item = service.toEventItem(m);
      final started = service.toEventItem(
        RbMatch(id: 12, sportType: 14, startMs: 1, title: 'C vs D'),
      );
      expect(item.category, 'fighting');
      expect(item.league, 'UFC');
      expect(item.rawSourceKey, 'rb|11|14');
      expect(item.isLive, isFalse);
      expect(started.isLive, isTrue);
      expect(started.feedsPending, isFalse);
    });
  });
}

final Uint8List _empty403 = Uint8List.fromList([60, 33, 68, 79, 67]);

/// A live HLS playlist with one relative segment.
final Uint8List _playlist = Uint8List.fromList(
  utf8.encode('#EXTM3U\n'
      '#EXT-X-VERSION:3\n'
      '#EXTINF:3.000,\n'
      'seg1.ts\n'),
);
