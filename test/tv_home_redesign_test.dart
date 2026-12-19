import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/core/tv_platform.dart';
import 'package:tmovies_flutter/data/db/app_db.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/features/details/details_screen.dart'
    show detailsProvider;
import 'package:tmovies_flutter/features/home/tv_home_screen.dart';

class _StubProfileIdNotifier extends ProfileIdNotifier {
  @override
  String build() => 'p1';
}

void main() {
  testWidgets(
      'TvHomeScreen updates dynamic hero from Continue Watching to catalog rows at 960x540 without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final cwMovie = ContinueWatchingData(
      tmdbId: 100,
      profileId: 'p1',
      ownerId: 'guest',
      mediaType: 'movie',
      title: 'The Good Lawyer',
      posterPath: null,
      season: null,
      episode: null,
      episodeTitle: null,
      episodeOverview: null,
      progressMs: 1200000, // 20 min
      durationMs: 7260000, // 121 min -> 101 min = 1 hour and 41 minutes remaining
      updatedAt: 1000,
    );

    final cwSeries = ContinueWatchingData(
      tmdbId: 200,
      profileId: 'p1',
      ownerId: 'guest',
      mediaType: 'tv',
      title: 'Lupin',
      posterPath: null,
      season: 4,
      episode: 8,
      episodeTitle: 'Finale',
      episodeOverview: null,
      progressMs: 2700000,
      durationMs: 3000000, // 5 minutes remaining
      updatedAt: 900,
    );

    final trendingMovie = TmdbItem(
      id: 300,
      title: 'Mission: Impossible - Rogue Nation',
      overview: 'Ethan Hunt takes on the Syndicate.',
      releaseDate: '2015-07-30',
      voteAverage: 7.9,
      mediaType: 'movie',
    );

    final trendingSeries = TmdbItem(
      id: 400,
      name: 'Brooklyn Nine-Nine',
      overview: 'Quirky detectives of the NYPD 99th precinct.',
      firstAirDate: '2013-09-17',
      voteAverage: 8.2,
      mediaType: 'tv',
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          formFactorProvider.overrideWithValue(FormFactor.tv),
          profileIdProvider.overrideWith(_StubProfileIdNotifier.new),
          profilesProvider.overrideWith(
            (ref) => Stream.value([
              const Profile(
                id: 'p1',
                ownerId: 'guest',
                name: 'mike',
                avatarColor: 0xFFE50914,
              ),
            ]),
          ),
          continueWatchingProvider.overrideWith(
            (ref) => Stream.value([cwMovie, cwSeries]),
          ),
          homeContentProvider.overrideWith(
            (ref) async => HomeContent(
              heroItems: [trendingMovie],
              trending: [trendingMovie, trendingSeries],
              topRatedMovies: [trendingMovie],
              popularTv: [trendingSeries],
              scifiTv: [trendingSeries],
            ),
          ),
          titleLogoProvider.overrideWith((ref, key) async => null),
          detailsProvider.overrideWith((ref, args) async {
            if (args.$1 == 300) {
              return MovieDetailResponse(
                id: 300,
                title: 'Mission: Impossible - Rogue Nation',
                overview: 'Ethan Hunt takes on the Syndicate.',
                releaseDate: '2015-07-30',
                runtime: 131,
                voteAverage: 7.9,
                releaseDates: ReleaseDatesResponse(
                  results: [
                    ReleaseDateCountry(
                      country: 'US',
                      releaseDates: [ReleaseDate(certification: 'PG-13')],
                    ),
                  ],
                ),
              );
            }
            return MovieDetailResponse(
              id: args.$1,
              title: 'Title ${args.$1}',
              numberOfSeasons: 8,
            );
          }),
        ],
        child: const MaterialApp(home: TvHomeScreen()),
      ),
    );

    await tester.pumpAndSettle();

    // First CW item autofocused -> Continue Watching hero mode.
    expect(find.text('Continue Watching for mike'), findsOneWidget);
    expect(find.text('CONTINUE WATCHING'), findsOneWidget);
    expect(find.text('The Good Lawyer'), findsWidgets);
    expect(find.text('1 hour and 41 minutes remaining'), findsOneWidget);

    // DPAD-RIGHT -> focuses Lupin (CW series).
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();

    expect(find.text('Season 4 Episode 8'), findsOneWidget);
    expect(find.text('5 minutes remaining'), findsOneWidget);

    // DPAD-DOWN -> moves to Trending Now row and updates hero dynamically.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 220));
    await tester.pumpAndSettle();

    expect(find.text('Trending Now'), findsOneWidget);
    expect(find.text('Mission: Impossible - Rogue Nation'), findsWidgets);
    expect(find.text('2015'), findsOneWidget);
    expect(find.text('2h 11m'), findsOneWidget);
    expect(find.text('PG-13'), findsOneWidget);
    expect(find.text('#1 in Top 10 Today'), findsOneWidget);
    expect(find.text('T'), findsOneWidget);
    expect(find.text('TMovies'), findsOneWidget);
  });
}
