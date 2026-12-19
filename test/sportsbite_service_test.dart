import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart'
    show RbFetch, RbHttpResponse;
import 'package:tmovies_flutter/services/sports/sportsbite_service.dart';

import 'rblive_fixtures.dart';

void main() {
  const api = 'https://sportsbite.org/api';
  const embed = 'https://embed.sportsbite.org';

  /// A `/api/schedule` event as observed live (2026-12-13): epoch **ms**,
  /// team objects with logos, `streams[].id` = `s-…`.
  Map<String, Object?> scheduleEvent({
    String id = 'evt-03750ec8a9801f79ed2a9622',
    String status = 'live',
    String sport = 'hockey',
    String title = 'Utah Mammoth vs. Chicago Blackhawks',
    String home = 'Utah Mammoth',
    String away = 'Chicago Blackhawks',
    int timestampMs = 1797120000000, // 2026-12-13T00:00:00Z
    List<String> sids = const [
      's-c47fc8861df7ce373ffd',
      's-636209c9fbf303fcf471',
    ],
    String league = 'NHL',
  }) => {
    'id': id,
    'status': status,
    'sport': sport,
    'title': title,
    'timestamp': timestampMs,
    'starts_at': '2026-12-13T00:00:00.000Z',
    'tournament': {'name': league, 'logo': 'https://x/lg.png'},
    'teams': {
      'home': {'name': home, 'logo': 'https://x/h.png'},
      'away': {'name': away, 'logo': 'https://x/a.png'},
    },
    'streams': [
      for (final s in sids)
        {
          'id': s,
          'name': 'Server 1',
          'quality': 'FHD',
          'language': 'English',
          'embed_url': '$embed/selfhost/e/$s',
        },
    ],
  };

  /// The shell's marker line, exactly as served (`?raw=1` page).
  String shellHtml(String path) =>
      '<html><head><script>var source = window.atob('
      '"${base64.encode(utf8.encode(path))}");</script></head></html>';

  const master =
      '#EXTM3U\n'
      '#EXT-X-VERSION:3\n'
      '#EXT-X-STREAM-INF:BANDWIDTH=5600000,RESOLUTION=1920x1080,FRAME-RATE=29.970\n'
      '/v/UKVHWypeWQDoyBb1-jsXZmF0CE1sA813Wp6TKyy8ndYT1OqF76s\n';
  const media =
      '#EXTM3U\n#EXT-X-TARGETDURATION:5\n'
      '#EXTINF:4.0,\nhttps://seg.cr7goated.site/9b/ef.ts\n';

  /// Every step of the pipeline, in call order: resolve → shell → master →
  /// variant. Unknown paths 404 like the fixture router does by default.
  RbFetch pipelineFetch({
    String resolverStatus = 'ready',
    List<String>? calls,
    bool masterDown = false,
  }) => routeFetch({
    '$embed/schedule-embed/resolve': () => ok(
      utf8.encode(
        jsonEncode({
          'status': resolverStatus,
          'inner': '/selfhost/e/s-c47fc8861df7ce373ffd?raw=1',
          'key': 's-c47fc8861df7ce373ffd',
        }),
      ),
    ),
    '$embed/selfhost/e/s-c47fc8861df7ce373ffd': () => ok(
      utf8.encode(
        shellHtml('/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0'),
      ),
    ),
    '$embed/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0': () =>
        masterDown
        ? RbHttpResponse(status: 404, body: Uint8List(0))
        : ok(utf8.encode(master)),
    '$embed/v/UKVHWypeWQDoyBb1-jsXZmF0CE1sA813Wp6TKyy8ndYT1OqF76s': () =>
        ok(utf8.encode(media)),
  }, calls: calls);

  /// Wraps [routeFetch] so the headers each call received are observable —
  /// the embed host's 403-on-non-browser-UA rule lives or dies on them.
  RbFetch recordingFetch(RbFetch inner, {Map<String, String>? seen}) =>
      (url, {headers}) async {
        if (seen != null && headers != null) seen.addAll(headers);
        return inner(url, headers: headers);
      };

  group('eventFromSchedule', () {
    test('maps the live event: ms → s, sids packed, badges and league', () {
      final e = SportsBiteService.eventFromSchedule(scheduleEvent());
      expect(e, isNotNull);
      expect(e!.id, 'evt-03750ec8a9801f79ed2a9622');
      expect(e.title, 'Utah Mammoth vs. Chicago Blackhawks');
      expect(e.category, 'hockey');
      expect(e.league, 'NHL');
      expect(e.timestampSeconds, 1797120000); // ms divided down
      expect(e.homeTeam, 'Utah Mammoth');
      expect(e.awayTeam, 'Chicago Blackhawks');
      expect(e.homeTeamBadge, 'https://x/h.png');
      expect(e.isLive, isTrue);
      expect(e.feedsPending, isFalse);
      expect(
        e.rawSourceKey,
        'sb|s-c47fc8861df7ce373ffd,s-636209c9fbf303fcf471',
      );
    });

    test('upcoming event is pending, not live', () {
      final e = SportsBiteService.eventFromSchedule(
        scheduleEvent(status: 'upcoming'),
      );
      expect(e!.isLive, isFalse);
      expect(e.feedsPending, isTrue);
    });

    test('fights carry empty team names — the title survives', () {
      final e = SportsBiteService.eventFromSchedule(
        scheduleEvent(
          title: 'UFC 335: Oliveira vs Lopes',
          home: '',
          away: '',
          sport: 'fighting',
        ),
      );
      expect(e!.title, 'UFC 335: Oliveira vs Lopes');
      expect(e.homeTeam, isEmpty);
    });

    test('unusable payloads are rejected', () {
      expect(SportsBiteService.eventFromSchedule(null), isNull);
      expect(SportsBiteService.eventFromSchedule('nope'), isNull);
      expect(SportsBiteService.eventFromSchedule({'status': 'live'}), isNull);
    });
  });

  group('extractShellSource', () {
    test('decodes the atob marker to the /k/ path', () {
      expect(
        SportsBiteService.extractShellSource(
          shellHtml('/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0'),
        ),
        '/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0',
      );
    });

    test('accepts single quotes and surrounding script noise', () {
      expect(
        SportsBiteService.extractShellSource(
          "var source = window.atob('${base64.encode(utf8.encode('/k/abc'))}');",
        ),
        '/k/abc',
      );
    });

    test('rejects a missing marker, a foreign path and broken base64', () {
      expect(SportsBiteService.extractShellSource('<html></html>'), isNull);
      expect(
        SportsBiteService.extractShellSource(shellHtml('/other/path')),
        isNull,
      );
      expect(
        SportsBiteService.extractShellSource('window.atob("!!!not-b64!!!")'),
        isNull,
      );
    });
  });

  group('master playlist parsing', () {
    test('pickVariant takes the first URI line, skipping tags', () {
      expect(
        SportsBiteService.pickVariant(master),
        '/v/UKVHWypeWQDoyBb1-jsXZmF0CE1sA813Wp6TKyy8ndYT1OqF76s',
      );
      expect(
        SportsBiteService.pickVariant('#EXTM3U\n#EXT-X-ENDLIST\n'),
        isNull,
      );
    });

    test('variantQuality reads the RESOLUTION height', () {
      expect(SportsBiteService.variantQuality(master), '1080p');
      expect(SportsBiteService.variantQuality('#EXTM3U\n'), isNull);
    });
  });

  group('matchFor', () {
    SportEventItem rb({
      String home = 'Utah Mammoth',
      String away = 'Chicago Blackhawks',
      String title = 'Utah Mammoth vs Chicago Blackhawks',
      int ts = 1797120000,
    }) => SportEventItem(
      id: 'rb-1',
      title: title,
      category: 'hockey',
      timestampSeconds: ts,
      homeTeam: home,
      awayTeam: away,
    );

    SportEventItem sb({
      String home = 'Utah Mammoth',
      String away = 'Chicago Blackhawks',
      String title = 'Utah Mammoth vs. Chicago Blackhawks',
      int ts = 1797120000,
      bool live = true,
      String? key = 'sb|s-1',
    }) => SportEventItem(
      id: 'evt-1',
      title: title,
      category: 'hockey',
      timestampSeconds: ts,
      homeTeam: home,
      awayTeam: away,
      isLive: live,
      rawSourceKey: key,
    );

    test('matches identical teams inside the window', () {
      expect(SportsBiteService.matchFor(rb(), [sb()]), isNotNull);
    });

    test('matches teams in either order', () {
      expect(
        SportsBiteService.matchFor(rb(), [
          sb(home: 'Chicago Blackhawks', away: 'Utah Mammoth'),
        ]),
        isNotNull,
      );
    });

    test('a shortened team name contained in the other’s still matches', () {
      expect(
        SportsBiteService.matchFor(rb(home: 'Chicago', away: 'Utah Mammoth'), [
          sb(home: 'Utah Mammoth', away: 'Chicago Blackhawks'),
        ]),
        isNotNull,
      );
    });

    test('kickoffs further apart than the window do not match', () {
      // 1797120000 − 12 h.
      expect(
        SportsBiteService.matchFor(rb(), [sb(ts: 1797120000 - 43200)]),
        isNull,
      );
    });

    test('fights (no team names) match on the title', () {
      expect(
        SportsBiteService.matchFor(
          rb(home: '', away: '', title: 'UFC 335: Oliveira vs Lopes'),
          [
            sb(
              home: '',
              away: '',
              title: 'UFC 335: Oliveira vs Lopes',
              live: true,
            ),
          ],
        ),
        isNotNull,
      );
      expect(
        SportsBiteService.matchFor(
          rb(home: '', away: '', title: 'UFC 335: Oliveira vs Lopes'),
          [sb(home: '', away: '', title: 'Bellator 300: Nurmagomedov vs ...')],
        ),
        isNull,
      );
    });

    test('without timestamps only a live candidate is accepted', () {
      expect(
        SportsBiteService.matchFor(rb(ts: 0), [sb(ts: 0, live: false)]),
        isNull,
      );
      expect(
        SportsBiteService.matchFor(rb(ts: 0), [sb(ts: 0, live: true)]),
        isNotNull,
      );
    });

    test('candidates without streams or a mismatch are skipped', () {
      expect(SportsBiteService.matchFor(rb(), []), isNull);
      expect(
        SportsBiteService.matchFor(rb(), [
          sb(key: null, home: 'Other', away: 'Teams'),
        ]),
        isNull,
      );
    });
  });

  group('loadEvents', () {
    test('parses the schedule payload into events', () async {
      final fetch = routeFetch({
        '$api/schedule': () => ok(
          utf8.encode(
            jsonEncode({
              'version': '1.0',
              'timezone': 'UTC',
              'pagination': {'page': 1, 'limit': 100, 'total': 1, 'pages': 1},
              'events': [scheduleEvent()],
            }),
          ),
        ),
      });
      final events = await SportsBiteService(fetch: fetch).loadEvents();
      expect(events, hasLength(1));
      expect(events.first.rawSourceKey, startsWith('sb|'));
    });

    test('a non-200 schedule answers an empty list, never throws', () async {
      final fetch = routeFetch({
        '$api/schedule': () => RbHttpResponse(status: 403, body: Uint8List(0)),
      });
      expect(await SportsBiteService(fetch: fetch).loadEvents(), isEmpty);
    });
  });

  group('resolveStreams', () {
    test(
      'walks resolve → shell → master → variant into a playable feed',
      () async {
        final calls = <String>[];
        final seen = <String, String>{};
        final fetch = recordingFetch(pipelineFetch(calls: calls), seen: seen);
        final feeds = await SportsBiteService(fetch: fetch)
            .resolveStreams('sb|s-c47fc8861df7ce373ffd');

        expect(feeds, hasLength(1));
        final feed = feeds.first;
        expect(feed.playable, isTrue);
        expect(
          feed.url,
          '$embed/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0',
        );
        expect(feed.quality, '1080p');
        expect(feed.name, 'SportsBite 1');
        // The embed host 403s non-browser UAs — every call must carry one.
        expect(seen['user-agent'], contains('Mozilla/5.0'));
        expect(calls, hasLength(4)); // resolve, shell, master, variant
      },
    );

    test('a resolver that has not started yields no feed', () async {
      final fetch = pipelineFetch(resolverStatus: 'not_started');
      final feeds = await SportsBiteService(fetch: fetch)
          .resolveStreams('sb|s-c47fc8861df7ce373ffd');
      expect(feeds, isEmpty);
    });

    test(
      'a ready feed with a dead master is offered but marked unplayable',
      () async {
        final fetch = pipelineFetch(masterDown: true);
        final feeds = await SportsBiteService(fetch: fetch)
            .resolveStreams('sb|s-c47fc8861df7ce373ffd');
        expect(feeds, hasLength(1));
        expect(feeds.first.playable, isFalse);
        expect(feeds.first.note, contains('master'));
        expect(feeds.first.url, isEmpty);
      },
    );

    test('at most maxServers servers are walked', () async {
      final calls = <String>[];
      final fetch = pipelineFetch(calls: calls);
      final sids = List.generate(6, (i) => 's-server$i').join(',');
      await SportsBiteService(fetch: fetch).resolveStreams('sb|$sids');
      // Only the first sid routes to a resolver fixture; the rest 404 — but
      // the walk itself must stop at the cap regardless.
      expect(
        calls.where((u) => u.contains('/resolve')).length,
        lessThanOrEqualTo(SportsBiteService.maxServers),
      );
    });

    test('the sb| prefix is optional — a bare id list resolves too', () async {
      final fetch = pipelineFetch();
      final feeds = await SportsBiteService(fetch: fetch)
          .resolveStreams('s-c47fc8861df7ce373ffd');
      expect(feeds, hasLength(1));
    });
  });

  group('channel warm-up', () {
    /// Master answers `503 channel warming` twice (instant `retry_after:0`),
    /// then the playlist — the state their own player retries through.
    test('a master that warms up within the budget becomes playable', () async {
      var masterHits = 0;
      final fetch = routeFetch({
        '$embed/schedule-embed/resolve': () => ok(
          utf8.encode(
            jsonEncode({
              'status': 'ready',
              'inner': '/selfhost/e/s-c47fc8861df7ce373ffd?raw=1',
            }),
          ),
        ),
        '$embed/selfhost/e/s-c47fc8861df7ce373ffd': () =>
            ok(utf8.encode(shellHtml('/k/warmup'))),
        '$embed/k/warmup': () {
          masterHits++;
          if (masterHits < 3) {
            return RbHttpResponse(
              status: 503,
              body: utf8.encode('{"error":"channel warming","retry_after":0}'),
            );
          }
          return ok(utf8.encode(master));
        },
        '$embed/v/UKVHWypeWQDoyBb1-jsXZmF0CE1sA813Wp6TKyy8ndYT1OqF76s': () =>
            ok(utf8.encode(media)),
      });
      final feeds = await SportsBiteService(fetch: fetch)
          .resolveStreams('sb|s-c47fc8861df7ce373ffd');
      expect(feeds, hasLength(1));
      expect(feeds.first.playable, isTrue, reason: feeds.first.note);
      expect(masterHits, 3);
    });

    test(
      'a variant that never warms is marked unplayable, not dropped',
      () async {
        final fetch = routeFetch({
          '$embed/schedule-embed/resolve': () => ok(
            utf8.encode(
              jsonEncode({
                'status': 'ready',
                'inner': '/selfhost/e/s-c47fc8861df7ce373ffd?raw=1',
              }),
            ),
          ),
          '$embed/selfhost/e/s-c47fc8861df7ce373ffd': () =>
              ok(utf8.encode(shellHtml('/k/warmup'))),
          '$embed/k/warmup': () => ok(utf8.encode(master)),
          '$embed/v/UKVHWypeWQDoyBb1-jsXZmF0CE1sA813Wp6TKyy8ndYT1OqF76s': () =>
              RbHttpResponse(
                status: 503,
                body: utf8.encode(
                  '{"error":"channel warming","retry_after":0}',
                ),
              ),
        });
        final feeds = await SportsBiteService(fetch: fetch)
            .resolveStreams('sb|s-c47fc8861df7ce373ffd');
        expect(feeds, hasLength(1));
        expect(feeds.first.playable, isFalse);
        expect(feeds.first.note, 'channel warming');
      },
    );

    test('an fg-sh- prefixed id (forestgump form) resolves too', () async {
      final fetch = pipelineFetch();
      final feeds = await SportsBiteService(fetch: fetch)
          .resolveStreams('sb|fg-sh-c47fc8861df7ce373ffd');
      expect(feeds, hasLength(1));
      expect(feeds.first.playable, isTrue);
    });
  });

  group('player predicates', () {
    test('a SportsBite master URL is plain HLS for the native engine', () {
      const url =
          '$embed/k/pTIG9Ls0yJM3IZ7N00Dc08Pv_0bhd5CjmfNLhHgI2zqaCic6Dl0';
      expect(needsRbWebPlayer(url), isFalse);
      expect(isRelayFeed(url), isFalse);
    });
  });

  group('SportsServer tab', () {
    test('SportsBite is a regular source tab like the other four', () {
      expect(SportsServer.values, contains(SportsServer.sportsbite));
      expect(SportsServer.sportsbite.label, 'SportsBite');
      expect(SportsServer.values.length, 5);
    });
  });
}
