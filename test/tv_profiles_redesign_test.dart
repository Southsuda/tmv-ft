import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/core/tv_platform.dart';
import 'package:tmovies_flutter/data/db/app_db.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/features/profiles/tv_profiles_screen.dart';

class _StubProfileIdNotifier extends ProfileIdNotifier {
  @override
  String build() => 'p2';
}

void main() {
  testWidgets(
      'TvProfilesScreen renders vertical profile stack, inline name & edit pencil, and Top-10 panning showcase at 960x540 without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final trendingMovie = TmdbItem(
      id: 777,
      title: 'Guarding Stars',
      overview: 'A holiday romance.',
      genreIds: [28, 878, 53], // Action, Sci-Fi, Thriller
      mediaType: 'movie',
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
                name: 'alice',
                avatarColor: 0xFFE50914,
              ),
              const Profile(
                id: 'p2',
                ownerId: 'guest',
                name: 'mike',
                avatarColor: 0xFF2563EB,
              ),
            ]),
          ),
          downloadsProvider
              .overrideWith((ref) => Stream.value(const <DownloadedItem>[])),
          homeContentProvider.overrideWith(
            (ref) async => HomeContent(
              heroItems: [trendingMovie],
              trending: [trendingMovie],
              topRatedMovies: const [],
              popularTv: const [],
              scifiTv: const [],
            ),
          ),
          titleLogoProvider.overrideWith((ref, key) async => null),
        ],
        child: const MaterialApp(
          home: TvProfilesScreen(gate: false),
        ),
      ),
    );

    // Let async providers and post-frame autofocus settle without waiting for
    // the 6-second continuous backdrop pan animation.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.text('TMOVIES'), findsOneWidget);
    expect(find.text('Choose a Profile'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'profile:p2');
    expect(find.text('mike'), findsOneWidget);
    expect(find.text('alice'), findsNothing);

    // Bottom-right Top-10 showcase checks.
    expect(find.text('TOP'), findsOneWidget);
    expect(find.text('10'), findsOneWidget);
    expect(find.text('#1 in Movies Today'), findsOneWidget);
    expect(find.text('Action   ·   Sci-Fi   ·   Thriller'), findsOneWidget);

    // DPAD-LEFT focuses the inline pencil edit button for p2.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 200));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'profile-edit:p2');

    // DPAD-RIGHT returns focus to p2 profile tile.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 200));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'profile:p2');

    // DPAD-UP moves focus to alice (p1) and shows her inline name.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump(const Duration(milliseconds: 200));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'profile:p1');
    expect(find.text('alice'), findsOneWidget);
    expect(find.text('mike'), findsNothing);
  });
}
