import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/play_sources.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/core/tv_platform.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/features/details/details_screen.dart'
    show
        collectionProvider,
        creditsProvider,
        detailsProvider,
        moreLikeThisProvider,
        seasonDetailsProvider;
import 'package:tmovies_flutter/features/details/tv_details_screen.dart';

class _StubProfileIdNotifier extends ProfileIdNotifier {
  @override
  String build() => 'p1';
}

class _StubPlaybackSettingsNotifier extends PlaybackSettingsNotifier {
  @override
  PlaybackSettings build() => const PlaybackSettings();
}

void main() {
  testWidgets(
      'TvDetailsScreen supports vertical action menu, 2-pane Episodes selector, and More Like This browser with focus restoration',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tvDetail = MovieDetailResponse(
      id: 1396,
      name: 'Breaking Bad',
      overview: 'A chemistry teacher turns to cooking methamphetamine.',
      firstAirDate: '2008-01-20',
      numberOfSeasons: 2,
      voteAverage: 8.9,
      seasons: [
        Season(id: 1, seasonNumber: 1, name: 'Season 1', episodeCount: 7),
        Season(id: 2, seasonNumber: 2, name: 'Season 2', episodeCount: 13),
      ],
      createdBy: [Creator(id: 1, name: 'Vince Gilligan')],
      contentRatings: ContentRatingsResponse(
        results: [
          ContentRatingCountry(
            country: 'US',
            rating: '18+',
            descriptors: ['Violence', 'Language'],
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          formFactorProvider.overrideWithValue(FormFactor.tv),
          profileIdProvider.overrideWith(_StubProfileIdNotifier.new),
          playbackSettingsProvider
              .overrideWith(_StubPlaybackSettingsNotifier.new),
          watchlistProvider.overrideWith((ref) => Stream.value(const [])),
          continueWatchingProvider
              .overrideWith((ref) => Stream.value(const [])),
          episodeProgressMapProvider
              .overrideWith((ref, arg) => Stream.value(const <int, double>{})),
          titleLogoProvider.overrideWith((ref, key) async => null),
          detailsProvider.overrideWith((ref, args) async => tvDetail),
          creditsProvider.overrideWith(
            (ref, args) async => CreditsResponse(
              cast: [
                CastMember(
                    id: 1, name: 'Bryan Cranston', character: 'Walter White'),
                CastMember(
                    id: 2, name: 'Aaron Paul', character: 'Jesse Pinkman'),
              ],
              crew: [],
            ),
          ),
          collectionProvider.overrideWith((ref, args) async => null),
          moreLikeThisProvider.overrideWith(
            (ref, args) async => [
              TmdbItem(
                id: 60059,
                name: 'Better Call Saul',
                overview: 'The trials of criminal lawyer Jimmy McGill.',
                firstAirDate: '2015-02-08',
                voteAverage: 8.7,
                mediaType: 'tv',
              ),
            ],
          ),
          seasonDetailsProvider.overrideWith((ref, args) async {
            if (args.$2 == 2) {
              return SeasonDetails(
                id: 2,
                seasonNumber: 2,
                episodes: [
                  Episode(
                    id: 201,
                    episodeNumber: 1,
                    name: 'Seven Thirty-Seven',
                    overview: 'Walt and Jesse realize Tuco is unhinged.',
                    runtime: 47,
                  ),
                ],
              );
            }
            return SeasonDetails(
              id: 1,
              seasonNumber: 1,
              episodes: [
                Episode(
                  id: 101,
                  episodeNumber: 1,
                  name: 'Pilot',
                  overview: 'Diagnosed with terminal lung cancer.',
                  runtime: 58,
                ),
              ],
            );
          }),
        ],
        child: const MaterialApp(
          home: TvDetailsScreen(itemId: 1396, itemType: 'tv'),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Overview checks.
    expect(find.text('Breaking Bad'), findsOneWidget);
    expect(find.text('Play Season 1: Episode 1'), findsOneWidget);
    expect(find.text('More Episodes'), findsOneWidget);
    expect(find.text('More Like This'), findsOneWidget);
    expect(find.text('Source & Subtitles'), findsOneWidget);
    expect(find.text('Add to My List'), findsOneWidget);
    expect(find.text('Credits & More Info'), findsOneWidget);
    expect(find.text('Cast: Bryan Cranston, Aaron Paul'), findsOneWidget);
    expect(find.text('Creator: Vince Gilligan'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:play');

    // Navigate down to More Episodes and open 2-pane selector.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:episodes');

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.text('Season 1'), findsWidgets);
    expect(find.text('S1: E1'), findsOneWidget);
    expect(find.text('Pilot'), findsOneWidget);
    expect(find.text('(58m)'), findsOneWidget);

    // Move left from episode card to Season 1, then down to Season 2.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'ep_season:1');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'ep_season:2');
    expect(find.text('S2: E1'), findsOneWidget);
    expect(find.text('Seven Thirty-Seven'), findsOneWidget);

    // Press BACK (didPop via Navigator.maybePop or PopScope) -> test Escape/BACK:
    // PopScope on TvEpisodesSelector handles system back; simulate route pop.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // Focus restored to More Episodes in overview.
    expect(find.text('Play Season 1: Episode 1'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:episodes');

    // Open More Like This.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:more');

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    expect(find.text('More like this'), findsOneWidget);
    expect(find.text('Better Call Saul'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:more');
  });

  testWidgets(
      'TvDetailsScreen renders Movie layout with Most Liked, Cast, Director, and Collection',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final movieDetail = MovieDetailResponse(
      id: 462,
      title: 'Erin Brockovich',
      overview: 'A single mother fights corporate water contamination.',
      releaseDate: '2000-03-17',
      runtime: 131,
      voteAverage: 7.5,
      releaseDates: ReleaseDatesResponse(
        results: [
          ReleaseDateCountry(
            country: 'US',
            releaseDates: [
              ReleaseDate(certification: '16+', descriptors: ['Language']),
            ],
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          formFactorProvider.overrideWithValue(FormFactor.tv),
          profileIdProvider.overrideWith(_StubProfileIdNotifier.new),
          playbackSettingsProvider
              .overrideWith(_StubPlaybackSettingsNotifier.new),
          watchlistProvider.overrideWith((ref) => Stream.value(const [])),
          continueWatchingProvider
              .overrideWith((ref) => Stream.value(const [])),
          titleLogoProvider.overrideWith((ref, key) async => null),
          detailsProvider.overrideWith((ref, args) async => movieDetail),
          creditsProvider.overrideWith(
            (ref, args) async => CreditsResponse(
              cast: [
                CastMember(id: 1, name: 'Julia Roberts'),
                CastMember(id: 2, name: 'Albert Finney'),
              ],
              crew: [
                CrewMember(id: 3, name: 'Steven Soderbergh', job: 'Director'),
              ],
            ),
          ),
          collectionProvider.overrideWith(
            (ref, args) async => CollectionResponse(
              id: 99,
              name: 'Legal Dramas Collection',
              parts: [
                TmdbItem(id: 500, title: 'Just Mercy', mediaType: 'movie'),
              ],
            ),
          ),
          moreLikeThisProvider.overrideWith((ref, args) async => const []),
        ],
        child: const MaterialApp(
          home: TvDetailsScreen(itemId: 462, itemType: 'movie'),
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(find.text('Erin Brockovich'), findsOneWidget);
    expect(find.text('2h 11m'), findsOneWidget);
    expect(find.text('16+'), findsOneWidget);
    expect(find.text('Most Liked  ·  ★ 7.5'), findsOneWidget);
    expect(find.text('Cast: Julia Roberts, Albert Finney'), findsOneWidget);
    expect(find.text('Director: Steven Soderbergh'), findsOneWidget);
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('More Episodes'), findsNothing);
    expect(find.text('Legal Dramas Collection'), findsOneWidget);
  });

  testWidgets(
      'TvDetailsScreen Credits & More Info renders 2-pane typographic layout with zero actor photos and restores focus on BACK',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final tvDetail = MovieDetailResponse(
      id: 245703,
      name: 'Black Doves',
      overview: 'A spy thriller set in London.',
      firstAirDate: '2026-01-01',
      numberOfSeasons: 2,
      voteAverage: 8.1,
      genres: [
        Genre(id: 18, name: 'TV Dramas'),
        Genre(id: 9648, name: 'TV Mysteries'),
      ],
      createdBy: [Creator(id: 10, name: 'Joe Barton')],
      contentRatings: ContentRatingsResponse(
        results: [
          ContentRatingCountry(
            country: 'US',
            rating: '18+',
            descriptors: ['Violence', 'Sex', 'Nudity', 'Language', 'Substances'],
          ),
        ],
      ),
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          formFactorProvider.overrideWithValue(FormFactor.tv),
          profileIdProvider.overrideWith(_StubProfileIdNotifier.new),
          playbackSettingsProvider
              .overrideWith(_StubPlaybackSettingsNotifier.new),
          watchlistProvider.overrideWith((ref) => Stream.value(const [])),
          continueWatchingProvider
              .overrideWith((ref) => Stream.value(const [])),
          titleLogoProvider.overrideWith((ref, key) async => null),
          detailsProvider.overrideWith((ref, args) async => tvDetail),
          creditsProvider.overrideWith(
            (ref, args) async => CreditsResponse(
              cast: [
                CastMember(
                  id: 1,
                  name: 'Keira Knightley',
                  profilePath: '/keira.jpg',
                ),
                CastMember(
                  id: 2,
                  name: 'Ben Whishaw',
                  profilePath: '/ben.jpg',
                ),
              ],
              crew: [
                CrewMember(
                  id: 10,
                  name: 'Joe Barton',
                  job: 'Writer',
                  department: 'Writing',
                ),
              ],
            ),
          ),
          collectionProvider.overrideWith((ref, args) async => null),
          moreLikeThisProvider.overrideWith((ref, args) async => const []),
          seasonDetailsProvider.overrideWith(
            (ref, args) async =>
                SeasonDetails(id: 1, seasonNumber: 1, episodes: const []),
          ),
        ],
        child: const MaterialApp(
          home: TvDetailsScreen(itemId: 245703, itemType: 'tv'),
        ),
      ),
    );

    await tester.pumpAndSettle();

    // Navigate down from Play -> More Episodes -> More Like This -> Source -> My List -> Credits & More Info.
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:credits');

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();

    // Verify 2-pane typographic credits sections and zero actor images.
    expect(find.byType(CachedNetworkImage), findsNothing);
    expect(find.text('Creator'), findsNWidgets(2));
    expect(find.text('Writer'), findsNWidgets(2));
    expect(find.text('Cast'), findsNWidgets(2));
    expect(find.text('Genres'), findsNWidgets(2));
    expect(find.text('Maturity Rating'), findsNWidgets(2));
    expect(find.text('Joe Barton'), findsNWidgets(2));
    expect(find.text('Keira Knightley'), findsOneWidget);
    expect(find.text('Ben Whishaw'), findsOneWidget);
    expect(find.text('TV Dramas'), findsOneWidget);
    expect(find.text('Recommended for ages 18 and up'), findsOneWidget);
    expect(
      find.text('violence, sex, nudity, language, substances'),
      findsOneWidget,
    );

    // Traverse left menu: Creator -> Writer -> Cast.
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'credits:sec:creator',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'credits:sec:writer',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'credits:sec:cast',
    );

    // BACK returns to overview with focus restored on details:credits.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'details:credits');
  });
}
