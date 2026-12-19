import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';

void main() {
  group('Details More Modal logic', () {
    test('extracts certification and rating descriptors from releaseDates', () {
      final item = MovieDetailResponse.fromJson({
        'id': 100,
        'title': 'Test Movie',
        'release_dates': {
          'results': [
            {
              'iso_3166_1': 'US',
              'release_dates': [
                {
                  'certification': 'R',
                  'descriptors': ['Violence', 'Language', 'Substances'],
                }
              ]
            }
          ]
        },
      });

      expect(item.certification, 'R');
      expect(item.ratingDescriptors, ['Violence', 'Language', 'Substances']);
    });

    test('omits descriptors if none exist in releaseDates or contentRatings', () {
      final item = MovieDetailResponse.fromJson({
        'id': 101,
        'title': 'No Descriptors Movie',
        'release_dates': {
          'results': [
            {
              'iso_3166_1': 'US',
              'release_dates': [
                {
                  'certification': 'PG-13',
                  'descriptors': [],
                }
              ]
            }
          ]
        },
      });

      expect(item.certification, 'PG-13');
      expect(item.ratingDescriptors, isEmpty);
    });

    test('extracts TV content rating and descriptors', () {
      final item = MovieDetailResponse.fromJson({
        'id': 200,
        'name': 'Black Doves',
        'content_ratings': {
          'results': [
            {
              'iso_3166_1': 'US',
              'rating': 'TV-MA',
              'descriptors': ['violence', 'sex', 'nudity', 'language', 'substances'],
            }
          ]
        },
      });

      expect(item.certification, 'TV-MA');
      expect(item.ratingDescriptors, ['violence', 'sex', 'nudity', 'language', 'substances']);
    });

    test('parses keywords correctly for movie and TV', () {
      final movie = MovieDetailResponse.fromJson({
        'id': 300,
        'title': 'Movie',
        'keywords': {
          'keywords': [
            {'id': 1, 'name': 'suspenseful'},
            {'id': 2, 'name': 'action packed'},
          ]
        }
      });
      expect(movie.keywords, ['Suspenseful', 'Action packed']);

      final tv = MovieDetailResponse.fromJson({
        'id': 301,
        'name': 'Show',
        'keywords': {
          'results': [
            {'id': 1, 'name': 'witty'},
            {'id': 2, 'name': 'emotional'},
          ]
        }
      });
      expect(tv.keywords, ['Witty', 'Emotional']);
    });

    test('extracts unique writers from credits', () {
      final credits = CreditsResponse.fromJson({
        'cast': [],
        'crew': [
          {'id': 1, 'name': 'Joe Barton', 'job': 'Writer', 'department': 'Writing'},
          {'id': 1, 'name': 'Joe Barton', 'job': 'Screenplay', 'department': 'Writing'},
          {'id': 2, 'name': 'Jane Doe', 'job': 'Director', 'department': 'Directing'},
          {'id': 3, 'name': 'John Smith', 'job': 'Teleplay', 'department': 'Writing'},
        ]
      });

      final writers = <String>[];
      for (final c in credits.crew) {
        final job = c.job.toLowerCase();
        final dept = c.department?.toLowerCase() ?? '';
        if (dept == 'writing' ||
            job.contains('writer') ||
            job.contains('screenplay') ||
            job.contains('teleplay') ||
            job.contains('story')) {
          if (!writers.contains(c.name)) {
            writers.add(c.name);
          }
        }
      }

      expect(writers, ['Joe Barton', 'John Smith']);
    });
  });
}
