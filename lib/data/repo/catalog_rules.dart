/// Pure catalog rules shared by Search and Discover.
///
/// These live in their own file (not inside a widget) because they are the
/// actual behavioural contracts from `SearchViewModel.kt` / `DiscoverViewModel.kt`
/// and are covered by unit tests.
library;

import '../models/tmdb_models.dart';

/// Search only fires from 2 characters up (Kotlin: `if (query.length < 2)`).
const int kSearchMinChars = 2;

/// Kotlin: `delay(500)` before hitting `search/multi`.
const Duration kSearchDebounce = Duration(milliseconds: 500);

/// Discover pre-loads the next page when the last visible index is within this
/// many items of the end (`lastVisibleItemIndex > totalItemsNumber - 6`).
const int kDiscoverPrefetchWindow = 6;

/// The dedupe key used everywhere a list can double up: `${id}_${resolvedMediaType}`.
String catalogKey(int id, String resolvedMediaType) => '${id}_$resolvedMediaType';

/// `search/multi` also returns `person` results — keep only movie/TV, then dedupe.
List<TmdbItem> filterSearchResults(List<TmdbItem> raw) {
  final seen = <String>{};
  final out = <TmdbItem>[];
  for (final item in raw) {
    final type = item.resolvedMediaType;
    if (type != 'movie' && type != 'tv') continue;
    if (seen.add(catalogKey(item.id, type))) out.add(item);
  }
  return out;
}

/// Append a fetched page to what is already on screen, dropping duplicates
/// (multi-type endpoints can return the same id twice).
List<TmdbItem> mergeDiscoverPage(List<TmdbItem> existing, List<TmdbItem> incoming) {
  final seen = <String>{for (final e in existing) catalogKey(e.id, e.resolvedMediaType)};
  final out = List<TmdbItem>.of(existing);
  for (final item in incoming) {
    if (seen.add(catalogKey(item.id, item.resolvedMediaType))) out.add(item);
  }
  return out;
}

/// Discover sends years as `YYYY-01-01` / `YYYY-12-31` (DiscoverViewModel).
String? yearStart(String? year) => (year == null || year.isEmpty) ? null : '$year-01-01';
String? yearEnd(String? year) => (year == null || year.isEmpty) ? null : '$year-12-31';

/// `loadNextPage()` guard: never stack fetches, never page past the end.
bool canLoadNextPage({
  required int page,
  required int totalPages,
  required bool isLoading,
  required bool isFetchingNextPage,
}) =>
    !isLoading && !isFetchingNextPage && page < totalPages;

/// Discover pre-fetch trigger, measured in *pixels* rather than by rebuilding an
/// item index from the scroll offset.
///
/// Kotlin (`DiscoverScreen.kt`) fires when `lastVisibleItemIndex >
/// totalItemsNumber - 6`, i.e. within roughly two rows of the end of a 3-column
/// grid. Reconstructing that index from `offset / rowExtent` is unreliable (it
/// depends on the real row height, and it *never* reaches the last index), so
/// the same rule is applied to the remaining scroll distance instead: within
/// `kDiscoverPrefetchWindow / 3` rows of the bottom, fetch the next page.
/// Content shorter than the viewport has no scroll range left, so it also
/// prefetches — which is what makes the first screen fill up.
bool shouldPrefetchNextPage(
  double remainingPx, {
  double rowExtent = 186,
  int columns = 3,
}) =>
    remainingPx <= rowExtent * (kDiscoverPrefetchWindow / columns);

/// Sort labels — `getSortLabel()` in DiscoverScreen.kt.
const Map<String, String> kDiscoverSortLabels = {
  'popularity.desc': 'Most Popular',
  'vote_average.desc': 'Highest Rated',
  'primary_release_date.desc': 'Newest First',
  'primary_release_date.asc': 'Oldest First',
};

String discoverSortLabel(String sortBy) =>
    kDiscoverSortLabels[sortBy] ?? 'Most Popular';
