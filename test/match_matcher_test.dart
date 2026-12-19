import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/match_matcher.dart';

void main() {
  SportEventItem makeEvent({
    required String id,
    required String title,
    String category = 'football',
    String league = 'Premier League',
    int ts = 1700000000,
    String home = '',
    String away = '',
    bool isLive = true,
  }) =>
      SportEventItem(
        id: id,
        title: title,
        category: category,
        league: league,
        timestampSeconds: ts,
        homeTeam: home,
        awayTeam: away,
        isLive: isLive,
      );

  test('matches aliases across providers in strict priority order', () {
    final sb = makeEvent(
      id: 'sb1',
      title: 'Man Utd vs Spurs',
      home: 'Man Utd',
      away: 'Spurs',
    );
    final rb = makeEvent(
      id: 'rb1',
      title: 'Manchester United vs Tottenham Hotspur',
      home: 'Manchester United',
      away: 'Tottenham Hotspur',
      ts: 1700000600,
    );
    final lt = makeEvent(
      id: 'lt1',
      title: 'Tottenham vs Man United',
      home: 'Tottenham',
      away: 'Man United',
      ts: 1700000300,
    );
    final sf = makeEvent(
      id: 'sf1',
      title: 'Manchester United vs Spurs',
      category: 'soccer',
    );
    final ppv = makeEvent(
      id: 'ppv1',
      title: 'Manchester United vs Tottenham',
      category: 'soccer',
    );

    final merged = MatchMatcher.merge(
      sportsbite: [sb],
      rbLive: [rb],
      livetv: [lt],
      streamed: [sf],
      ppv: [ppv],
    );

    expect(merged, hasLength(1));
    expect(
      merged.first.providers.map((p) => p.server).toList(),
      [
        SportsServer.sportsbite,
        SportsServer.rbLive,
        SportsServer.livetv,
        SportsServer.streamed,
        SportsServer.ppv,
      ],
    );
  });

  test('does not merge men vs women or u21 squads', () {
    final men = makeEvent(
      id: 'sb1',
      title: 'Arsenal vs Chelsea',
      home: 'Arsenal',
      away: 'Chelsea',
    );
    final women = makeEvent(
      id: 'rb1',
      title: 'Arsenal Women vs Chelsea Women',
      home: 'Arsenal Women',
      away: 'Chelsea Women',
    );
    final u21 = makeEvent(
      id: 'lt1',
      title: 'Arsenal U21 vs Chelsea U21',
      home: 'Arsenal U21',
      away: 'Chelsea U21',
    );

    final merged = MatchMatcher.merge(
      sportsbite: [men],
      rbLive: [women],
      livetv: [u21],
    );

    expect(merged, hasLength(3));
  });

  test('separates NFL football from soccer', () {
    final nfl = makeEvent(
      id: 'sb1',
      title: 'Chiefs vs Bills',
      category: 'football',
      league: 'NFL',
      home: 'Chiefs',
      away: 'Bills',
    );
    final soccer = makeEvent(
      id: 'rb1',
      title: 'Chiefs vs Bills',
      category: 'soccer',
      league: 'Club Friendly',
      home: 'Chiefs',
      away: 'Bills',
    );

    final merged = MatchMatcher.merge(sportsbite: [nfl], rbLive: [soccer]);
    expect(merged, hasLength(2));
  });

  test('never merges two events from the same provider', () {
    final a = makeEvent(
      id: 'sb1',
      title: 'Lakers vs Celtics',
      category: 'basketball',
      league: 'NBA',
    );
    final b = makeEvent(
      id: 'sb2',
      title: 'LA Lakers vs Boston Celtics',
      category: 'basketball',
      league: 'NBA',
    );

    final merged = MatchMatcher.merge(sportsbite: [a, b]);
    expect(merged, hasLength(2));
  });
}
