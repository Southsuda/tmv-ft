import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/netplayz_scraper.dart';

void main() {
  test('keyword lowercases, plus-joins and encodes', () {
    expect(netplayzKeyword('The Matrix'), 'the%2Bmatrix');
  });

  group('match', () {
    const rows = [
      {'id': 1, 'title': 'The Matrix', 'movieType': 2},
      {'id': 2, 'title': 'The Matrix', 'movieType': 1},
      {'id': 3, 'title': 'Other', 'movieType': 2},
    ];

    test('movie wants movieType 2, exact title wins', () {
      expect(
        pickNetplayzMatch(rows, title: 'The Matrix', isTv: false)?['id'],
        1,
      );
    });

    test('tv wants non-2 movieType', () {
      expect(
        pickNetplayzMatch(rows, title: 'The Matrix', isTv: true)?['id'],
        2,
      );
    });

    test('falls back to the first row of the right type', () {
      expect(
        pickNetplayzMatch(rows, title: 'zzz', isTv: false)?['id'],
        1,
      );
    });

    test('no row of the right type is null', () {
      expect(
        pickNetplayzMatch(const [
          {'id': 9, 'title': 'x', 'movieType': 2},
        ], title: 'x', isTv: true),
        isNull,
      );
    });
  });

  group('episode', () {
    test('tv picks by number, movie takes the first', () {
      const episodes = [
        {'id': 'a', 'number': 1},
        {'id': 'b', 'number': 2},
      ];
      expect(pickNetplayzEpisode(episodes, 2)?['id'], 'b');
      expect(pickNetplayzEpisode(episodes, null)?['id'], 'a');
    });

    test('empty is null', () {
      expect(pickNetplayzEpisode([], 1), isNull);
      expect(pickNetplayzEpisode('junk', 1), isNull);
    });
  });

  group('video', () {
    test('free beats paid, resolution breaks ties', () {
      final best = pickNetplayzVideo([
        {'resolution': 1080, 'premiumProPermission': true},
        {'resolution': 480, 'premiumProPermission': false},
        {'resolution': 720, 'premiumProPermission': false},
      ]);
      expect(best?['resolution'], 720);
    });

    test('empty is null', () {
      expect(pickNetplayzVideo([]), isNull);
    });
  });

  group('track', () {
    test('languageId 1003 wins, else the first track', () {
      const tracks = [
        {'languageId': 1, 'name': 'Hindi'},
        {'languageId': 1003, 'name': 'English'},
      ];
      expect(pickNetplayzTrack(tracks)?['name'], 'English');
      expect(pickNetplayzTrack(const [
        {'languageId': 1},
      ])?['languageId'], 1);
      expect(pickNetplayzTrack([]), isNull);
    });
  });
}
