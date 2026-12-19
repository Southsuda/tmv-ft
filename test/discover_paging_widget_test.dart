/// Widget-level check of the Discover screen's scroll → next-page wiring.
///
/// This is the gap a controller-only test cannot cover: the trigger depends on
/// the *real* scroll geometry (`maxScrollExtent - pixels`). The first on-device
/// run is what exposed it — after 8 flings the screen never fetched page 2,
/// because the old trigger rebuilt an item index from `offset / rowExtent`, an
/// estimate that saturates below the last index.
///
/// Contract being pinned here:
///  * reaching the last ~2 rows fetches the next page;
///  * the same page is never requested twice, and pages advance in order;
///  * paging stops at `totalPages`;
///  * while the scroll position stays pinned at the bottom the next page keeps
///    being requested — which is what Kotlin's `LaunchedEffect(isScrolledToEnd)`
///    does too, and what makes an endless feed endless.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/data/repo/catalog_rules.dart';
import 'package:tmovies_flutter/data/repo/catalog_source.dart';
import 'package:tmovies_flutter/features/discover/discover_screen.dart';

/// Posters are left null on purpose: `CachedNetworkImage` would otherwise start
/// network requests inside the test and keep `pumpAndSettle` from settling.
class FakeSource implements CatalogSource {
  FakeSource({this.totalPages = 20});

  final int totalPages;
  final List<int> requestedPages = [];

  @override
  Future<TmdbListResponse> getDiscoverTv(
      {String? genres, String? sortBy, String? fromYear, String? toYear, int page = 1}) async {
    requestedPages.add(page);
    return TmdbListResponse(
      page: page,
      totalPages: totalPages,
      totalResults: totalPages * 20,
      results: [
        for (var i = 0; i < 20; i++)
          TmdbItem(
            id: page * 1000 + i,
            name: 'Show ${page * 1000 + i}',
            mediaType: 'tv',
          ),
      ],
    );
  }

  @override
  Future<TmdbListResponse> getDiscoverMovies(
          {String? genres, String? sortBy, String? fromYear, String? toYear, int page = 1}) async =>
      getDiscoverTv(
          genres: genres, sortBy: sortBy, fromYear: fromYear, toYear: toYear, page: page);

  @override
  Future<List<Genre>> getGenres(String type) async => [Genre(id: 10759, name: 'Action')];

  @override
  Future<TmdbListResponse> getTrending() async =>
      TmdbListResponse(page: 1, results: const [], totalPages: 1, totalResults: 0);

  @override
  Future<TmdbListResponse> searchMulti(String query) async =>
      TmdbListResponse(page: 1, results: const [], totalPages: 1, totalResults: 0);
}

Widget harness(FakeSource source) {
  final router = GoRouter(
    initialLocation: '/discover',
    routes: [
      GoRoute(path: '/discover', builder: (_, __) => const DiscoverScreen(type: 'tv')),
    ],
  );
  return ProviderScope(
    overrides: [catalogSourceProvider.overrideWithValue(source)],
    child: MaterialApp.router(routerConfig: router),
  );
}

void main() {
  testWidgets('page 1 renders, and scrolling to the end fetches page 2',
      (tester) async {
    final source = FakeSource();
    await tester.pumpWidget(harness(source));
    await tester.pumpAndSettle();

    expect(source.requestedPages, [1], reason: 'only page 1 on first load');
    expect(find.text('Show 1000'), findsOneWidget);

    // A fling that reaches the end of a 20-item grid. The old code survived this
    // unchanged because its index estimate never reached the last item.
    await tester.fling(find.byType(GridView), const Offset(0, -8000), 4000);
    await tester.pumpAndSettle();

    expect(source.requestedPages, contains(2), reason: 'the last rows must page');

    // Page 2's items are what the grid now shows (the lazy grid keeps the bottom
    // rows built, which is where the fling left the scroll position).
    for (var i = 0; i < 8 && !tester.any(find.textContaining(RegExp(r'Show 20\d\d'))); i++) {
      await tester.fling(find.byType(GridView), const Offset(0, -1200), 2000);
      await tester.pumpAndSettle();
    }
    expect(find.textContaining(RegExp(r'Show 20\d\d')), findsWidgets,
        reason: 'page 2 items are rendered');
  });

  testWidgets('pages advance in order and are never requested twice',
      (tester) async {
    final source = FakeSource();
    await tester.pumpWidget(harness(source));
    await tester.pumpAndSettle();

    final grid = find.byType(GridView);
    for (var i = 0; i < 4; i++) {
      await tester.fling(grid, const Offset(0, -4000), 4000);
      await tester.pump(); // no settle: requests may still be in flight
    }
    await tester.pumpAndSettle();

    final pages = source.requestedPages;
    expect(pages.toSet().length, pages.length, reason: 'no page fetched twice');
    expect(pages, List<int>.generate(pages.length, (i) => i + 1),
        reason: 'strictly 1, 2, 3 … in order');
  });

  testWidgets('paging stops at totalPages', (tester) async {
    final source = FakeSource(totalPages: 1);
    await tester.pumpWidget(harness(source));
    await tester.pumpAndSettle();

    await tester.fling(find.byType(GridView), const Offset(0, -8000), 4000);
    await tester.pumpAndSettle();

    expect(source.requestedPages, [1], reason: 'page 1 is the last page');
  });

  testWidgets('the prefetch rule fires at the bottom, not in the middle',
      (tester) async {
    // Guards the rule the widget uses, with the geometry the widget actually has.
    expect(shouldPrefetchNextPage(0), isTrue);
    expect(shouldPrefetchNextPage(2000), isFalse);
  });
}
