import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/services/introdb/introdb_models.dart';

void main() {
  group('MediaSegments.fromJson (TheIntroDB v4)', () {
    test('parses v4 MediaRecord with intro, recap, credits, and preview', () {
      final json = {
        'tvdb_id': 81189,
        'type': 'tv',
        'mapping': 'default',
        'intro': [
          {'start_ms': null, 'end_ms': 23000},
        ],
        'recap': [
          {'start_ms': 25000, 'end_ms': 85000},
        ],
        'credits': [
          {'start_ms': 2740000, 'end_ms': null},
        ],
        'preview': [
          {'start_ms': 2800000, 'end_ms': 2830000},
        ],
      };

      final parsed = MediaSegments.fromJson(json);
      expect(parsed.tvdbId, 81189);
      expect(parsed.mapping, 'default');
      expect(parsed.intro, hasLength(1));
      expect(parsed.recap, hasLength(1));
      expect(parsed.credits, hasLength(1));
      expect(parsed.preview, hasLength(1));

      // Null start_ms means 0ms
      expect(parsed.intro.first.effectiveStartMs, 0);
      expect(parsed.intro.first.effectiveEndMs(3000000), 23000);

      // Null end_ms means EOF (durationMs)
      expect(parsed.credits.first.effectiveStartMs, 2740000);
      expect(parsed.credits.first.effectiveEndMs(3000000), 3000000);
      expect(parsed.credits.first.reachesEndOfMedia(3000000), isTrue);
    });

    test('ignores non-media discriminated union kinds (versions, episodes)', () {
      expect(
        MediaSegments.fromJson({'kind': 'versions', 'versions': []}).isEmpty,
        isTrue,
      );
      expect(
        MediaSegments.fromJson({'kind': 'episodes', 'episodes': []}).isEmpty,
        isTrue,
      );
    });

    test('rejects degenerate segments where both start and end are null or inverted', () {
      final json = {
        'intro': [
          {'start_ms': null, 'end_ms': null},
          {'start_ms': 50000, 'end_ms': 10000},
        ],
      };
      expect(MediaSegments.fromJson(json).isEmpty, isTrue);
    });
  });

  group('SkipSegment.contains', () {
    test('matches inside interval and respects tail guard', () {
      const seg = SkipSegment(
        type: SegmentType.intro,
        rawStartMs: 10000,
        rawEndMs: 30000,
      );

      expect(seg.contains(9999, 600000), isFalse);
      expect(seg.contains(10000, 600000), isTrue);
      expect(seg.contains(29499, 600000), isTrue);
      // Within 500ms tail guard of end_ms (30000), contains is false so seeking
      // to 30000 does not re-trigger the segment.
      expect(seg.contains(29500, 600000), isFalse);
      expect(seg.contains(30000, 600000), isFalse);
    });
  });

  group('ExternalIds.fromJson', () {
    test('extracts imdb_id and tvdb_id from TMDB external_ids response', () {
      final ids = ExternalIds.fromJson({
        'imdb_id': 'tt0903747',
        'tvdb_id': 81189,
      });
      expect(ids.imdbId, 'tt0903747');
      expect(ids.tvdbId, 81189);
    });

    test('handles empty or zero ids as null', () {
      final ids = ExternalIds.fromJson({
        'imdb_id': '',
        'tvdb_id': 0,
      });
      expect(ids.imdbId, isNull);
      expect(ids.tvdbId, isNull);
    });
  });
}
