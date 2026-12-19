import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/data/repo/catalog_rules.dart';

TmdbItem item(int id, {String? mediaType, String? title, String? name}) => TmdbItem(
      id: id,
      mediaType: mediaType,
      title: title,
      name: name,
    );

void main() {
  group('search filtering (SearchViewModel: movie|tv + dedupe)', () {
    test('drops people and anything that is not movie/tv', () {
      final raw = [
        item(1, mediaType: 'movie', title: 'A'),
        item(2, mediaType: 'person', name: 'Some Actor'),
        item(3, mediaType: 'tv', name: 'B'),
      ];
      final out = filterSearchResults(raw);
      expect(out.map((e) => e.id), [1, 3]);
    });

    test('dedupes on id_resolvedMediaType, keeping the first occurrence', () {
      final raw = [
        item(7, mediaType: 'movie', title: 'First'),
        item(7, mediaType: 'movie', title: 'Duplicate'),
        item(7, mediaType: 'tv', name: 'Same id, other type'),
      ];
      final out = filterSearchResults(raw);
      expect(out.length, 2);
      expect(out.first.title, 'First');
      expect(out.last.name, 'Same id, other type');
    });

    test('resolves mediaType from title/name when the API omits it', () {
      expect(item(1, title: 'X').resolvedMediaType, 'movie');
      expect(item(1, name: 'X').resolvedMediaType, 'tv');
    });
  });

  group('discover paging', () {
    test('mergeDiscoverPage appends new items and drops duplicates', () {
      final page1 = [item(1, mediaType: 'movie'), item(2, mediaType: 'movie')];
      final page2 = [
        item(2, mediaType: 'movie'), // duplicate across pages
        item(3, mediaType: 'movie'),
      ];
      final merged = mergeDiscoverPage(page1, page2);
      expect(merged.map((e) => e.id), [1, 2, 3]);
    });

    test('dedupe key is id_resolvedMediaType', () {
      expect(catalogKey(5, 'tv'), '5_tv');
      final merged = mergeDiscoverPage(
        [item(5, mediaType: 'tv', name: 'Show')],
        [item(5, mediaType: 'movie', title: 'Film')],
      );
      expect(merged.length, 2, reason: 'same id, different type is not a duplicate');
    });

    test('canLoadNextPage blocks while loading and past the last page', () {
      expect(
          canLoadNextPage(
              page: 1, totalPages: 5, isLoading: false, isFetchingNextPage: false),
          isTrue);
      expect(
          canLoadNextPage(
              page: 5, totalPages: 5, isLoading: false, isFetchingNextPage: false),
          isFalse);
      expect(
          canLoadNextPage(
              page: 2, totalPages: 5, isLoading: true, isFetchingNextPage: false),
          isFalse);
      expect(
          canLoadNextPage(
              page: 2,
              totalPages: 5,
              isLoading: false,
              isFetchingNextPage: true),
          isFalse);
    });
  });

  group('discover parameters (DiscoverViewModel)', () {
    test('years are sent as YYYY-01-01 / YYYY-12-31', () {
      expect(yearStart('1999'), '1999-01-01');
      expect(yearEnd('1999'), '1999-12-31');
      expect(yearStart(null), isNull);
      expect(yearEnd(''), isNull);
    });

    test('sort labels match getSortLabel()', () {
      expect(discoverSortLabel('popularity.desc'), 'Most Popular');
      expect(discoverSortLabel('vote_average.desc'), 'Highest Rated');
      expect(discoverSortLabel('primary_release_date.desc'), 'Newest First');
      expect(discoverSortLabel('primary_release_date.asc'), 'Oldest First');
      expect(discoverSortLabel('nonsense'), 'Most Popular');
    });

    test('search thresholds: 2 chars, 500 ms', () {
      expect(kSearchMinChars, 2);
      expect(kSearchDebounce, const Duration(milliseconds: 500));
      expect(kDiscoverPrefetchWindow, 6);
    });
  });

  group('discover prefetch trigger (isScrolledToEnd)', () {
    // 186 px rows, 6 items to pre-load, 3 columns -> within ~2 rows of the end.
    test('fires near the bottom of the list', () {
      expect(shouldPrefetchNextPage(0), isTrue, reason: 'at the very end');
      expect(shouldPrefetchNextPage(100), isTrue);
      expect(shouldPrefetchNextPage(372), isTrue, reason: 'exactly 2 rows left');
    });

    test('does not fire in the middle of the list', () {
      expect(shouldPrefetchNextPage(373), isFalse);
      expect(shouldPrefetchNextPage(1000), isFalse);
      expect(shouldPrefetchNextPage(5000), isFalse);
    });

    test('fires when the content does not fill the viewport (no scroll range)', () {
      // maxScrollExtent == pixels == 0 -> remaining 0 -> the first screen fills up
      expect(shouldPrefetchNextPage(0), isTrue);
    });

    test('respects a two-column grid', () {
      // 6 items over 2 columns = 3 rows ~= 558 px of prefetch distance
      expect(shouldPrefetchNextPage(550, columns: 2), isTrue);
      expect(shouldPrefetchNextPage(560, columns: 2), isFalse);
    });
  });
}
