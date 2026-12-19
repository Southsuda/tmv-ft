import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';
import 'package:tmovies_flutter/services/sports/sports_service.dart';

void main() {
  test('SportsService loads live/all-today matches from Streamed.pk', () async {
    final service = SportsService();
    final matches = await service.loadStreamedMatches();

    print('Streamed matches loaded: ${matches.length}');
    if (matches.isNotEmpty) {
      final first = matches.first;
      print('First match: ${first.title} (${first.category}) time: ${first.timeFormatted}');
    }

    expect(matches, isNotEmpty);
    expect(matches.first.id, isNotEmpty);
  });

  test('SportsService loads streams from PPV.st', () async {
    final service = SportsService();
    final streams = await service.loadPpvStreams();

    print('PPV streams loaded: ${streams.length}');
    if (streams.isNotEmpty) {
      final first = streams.first;
      print('First PPV: ${first.title} (${first.category})');
    }

    expect(streams, isNotEmpty);
  });

  test('SportEventItem formatting and properties', () {
    const e = SportEventItem(
      id: '1',
      title: 'Arsenal vs Chelsea',
      category: 'football',
      timestampSeconds: 1770000000,
      homeTeam: 'Arsenal',
      awayTeam: 'Chelsea',
      isLive: true,
    );

    expect(e.hasTeams, isTrue);
    expect(e.isLive, isTrue);
    expect(e.timeFormatted, isNotEmpty);
  });
}
