import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rb_web_player.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

import 'rblive_fixtures.dart';

void main() {
  test('slugify mirrors the web player URL slugs', () {
    expect(RbWebPlayer.slugify('center court'), 'center-court');
    expect(
      RbWebPlayer.slugify('live vs cev beach volley european cup 2026 final'),
      'live-vs-cev-beach-volley-european-cup-2026-final',
    );
    expect(RbWebPlayer.slugify('Brazilian Serie A'), 'brazilian-serie-a');
    expect(
      RbWebPlayer.slugify('  Palmeiras - SP vs Remo - PA '),
      'palmeiras-sp-vs-remo-pa',
    );
  });

  test('sport slugs cover the live sport types', () {
    expect(RbWebPlayer.sportSlug(1), 'football');
    expect(RbWebPlayer.sportSlug(2), 'basketball');
    expect(RbWebPlayer.sportSlug(13), 'volleyball');
    expect(RbWebPlayer.sportSlug(99), 'others');
  });

  test('playerUrl builds the CEV player page exactly as served', () {
    expect(
      RbWebPlayer.playerUrl(
        base: 'https://site04.superabbit77hd.skin',
        matchId: 2265812,
        league: 'center court',
        title: 'live vs cev beach volley european cup 2026 final',
        sportType: 13,
      ),
      'https://site04.superabbit77hd.skin/id/volleyball/center-court-2265812/'
      'live-vs-cev-beach-volley-european-cup-2026-final.html?icg=SUQ(ID)',
    );
  });

  test('resolve finds the player page for a hedy feed URL', () async {
    const feedUrl = 'http://play.10xstm2.top/hedy/sx_925960/index.m3u8';
    final calls = <String>[];
    final fetch = routeFetch({
      '${RbWebPlayer.webHost}/sfverx/api/match/live': () => ok(
        envelope([
          ...pbRaw(
            1,
            matchBlock(
              id: 2265812,
              sportType: 13,
              startMs: 0,
              title: 'live vs cev beach volley european cup 2026 final',
              league: 'center court',
            ),
          ),
        ]),
      ),
      '${RbWebPlayer.webHost}/sfverx/api/match/detail': () => ok(
        matchDetail(
          matchId: 2265812,
          sportType: 13,
          feeds: [(id: 7, name: 'TyR', siteType: 2001)],
        ),
      ),
      '${RbWebPlayer.webHost}/api/stream/detail': () =>
          ok(streamDetail(streamId: 7, name: 'TyR', url: feedUrl)),
    }, calls: calls);
    final player = RbWebPlayer(fetch: fetch);

    final url = await player.resolve(feedUrl);
    expect(
      url,
      'https://site04.superabbit77hd.skin/id/volleyball/center-court-2265812/'
      'live-vs-cev-beach-volley-european-cup-2026-final.html?icg=SUQ(ID)',
    );

    // Cached: a second resolve makes no further API calls.
    final afterFirst = calls.length;
    expect(await player.resolve(feedUrl), url);
    expect(calls.length, afterFirst);
  });


  test('resolveMatch jumps straight to the known match', () async {
    const feedUrl = 'http://play.10xstm2.top/hedy/sx_925960/index.m3u8';
    final calls = <String>[];
    final fetch = routeFetch(
      {
        '${RbWebPlayer.webHost}/sfverx/api/match/live': () => ok(envelope([
              ...pbRaw(
                1,
                matchBlock(
                  id: 2265812,
                  sportType: 13,
                  startMs: 0,
                  title: 'live vs cev beach volley european cup 2026 final',
                  league: 'center court',
                ),
              ),
            ])),
        '${RbWebPlayer.webHost}/sfverx/api/match/detail': () => ok(
              matchDetail(
                matchId: 2265812,
                sportType: 13,
                feeds: [(id: 7, name: 'TyR', siteType: 2001)],
              ),
            ),
        '${RbWebPlayer.webHost}/api/stream/detail': () => ok(
              streamDetail(streamId: 7, name: 'TyR', url: feedUrl),
            ),
      },
      calls: calls,
    );
    final player = RbWebPlayer(fetch: fetch);
    final url = await player.resolveMatch(
      matchId: 2265812,
      sportType: 13,
      feedUrl: feedUrl,
    );
    expect(
      url,
      'https://site04.superabbit77hd.skin/id/volleyball/center-court-2265812/'
      'live-vs-cev-beach-volley-european-cup-2026-final.html?icg=SUQ(ID)',
    );
    // One list + one detail + one stream/detail — no full scan.
    expect(calls.length, 3);
  });

  test('resolve returns null when no live match carries the feed', () async {
    final fetch = routeFetch({
      '${RbWebPlayer.webHost}/sfverx/api/match/live': () =>
          ok(envelope(Uint8List(0))),
    });
    final player = RbWebPlayer(fetch: fetch);
    expect(
      await player.resolve('http://play.10xstm2.top/hedy/sx_000000/index.m3u8'),
      isNull,
    );
  });
}
