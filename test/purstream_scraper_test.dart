import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/purstream_scraper.dart';

void main() {
  group('pickPurstreamMatch', () {
    const items = [
      {'type': 'movie', 'title': 'The Matrix', 'release_date': '1999-03-31', 'id': 1},
      {'type': 'movie', 'title': 'The Matrix', 'release_date': '2021-01-01', 'id': 2},
      {'type': 'tv', 'title': 'The Matrix', 'release_date': '1999-03-31', 'id': 3},
    ];

    test('exact title plus year wins over same-name entries', () {
      final match =
          pickPurstreamMatch(items, type: 'movie', title: 'The Matrix', year: '1999');
      expect(match?['id'], 1);
    });

    test('wrong type never matches', () {
      final match =
          pickPurstreamMatch(items, type: 'tv', title: 'The Matrix', year: '1999');
      expect(match?['id'], 3);
    });

    test('falls back to the first entry of the right type', () {
      final match =
          pickPurstreamMatch(items, type: 'movie', title: 'Nope', year: '');
      expect(match?['id'], 1);
    });

    test('nothing of the right type is null', () {
      expect(
        pickPurstreamMatch(items, type: 'anime', title: 'The Matrix', year: ''),
        isNull,
      );
    });
  });

  group('parsePurstreamStream', () {
    test('first entry with a stream_url wins', () {
      final found = parsePurstreamStream({
        'type': 'success',
        'data': {
          'items': {
            'sources': [
              {'source_name': 'Alpha', 'format': 'hls'},
              {
                'source_name': 'Beta',
                'format': 'hls',
                'stream_url': 'https://cdn/x/b.m3u8',
              },
            ],
          },
        },
      });
      expect(found?.url, 'https://cdn/x/b.m3u8');
      expect(found?.quality, 'Beta');
    });

    test('failures and junk are null', () {
      expect(parsePurstreamStream({'type': 'error'}), isNull);
      expect(parsePurstreamStream(null), isNull);
      expect(
        parsePurstreamStream({
          'type': 'success',
          'data': {'items': {'sources': []}},
        }),
        isNull,
      );
    });
  });
}
