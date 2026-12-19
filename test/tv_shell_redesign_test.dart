import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:tmovies_flutter/app/tv_shell.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/core/tv_platform.dart';
import 'package:tmovies_flutter/data/db/app_db.dart';
import 'package:tmovies_flutter/shared/tv_widgets.dart';

class _StubProfileIdNotifier extends ProfileIdNotifier {
  @override
  String build() => 'p1';
}

void main() {
  Widget harness({String initialLocation = '/home'}) {
    final router = GoRouter(
      initialLocation: initialLocation,
      routes: [
        ShellRoute(
          builder: (_, state, child) =>
              TvShell(location: state.uri.toString(), child: child),
          routes: [
            GoRoute(
              path: '/home',
              builder: (_, __) => Padding(
                padding: const EdgeInsets.only(left: 68, top: 40),
                child: Row(
                  children: [
                    TvFocusable(
                      focusId: 'home:card0',
                      autofocus: true,
                      onSelect: () {},
                      child: const SizedBox(width: 112, height: 168),
                    ),
                    const SizedBox(width: 8),
                    TvFocusable(
                      focusId: 'home:card1',
                      onSelect: () {},
                      child: const SizedBox(width: 112, height: 168),
                    ),
                  ],
                ),
              ),
            ),
            GoRoute(
              path: '/tv/discover',
              builder: (_, state) => Text(
                'Discover:${state.uri.queryParameters['type']}',
              ),
            ),
            GoRoute(
              path: '/search',
              builder: (_, __) => const Text('SearchScreen'),
            ),
          ],
        ),
        GoRoute(
          path: '/profiles',
          builder: (_, __) => const Scaffold(body: Text('ProfilesGate')),
        ),
      ],
    );

    return ProviderScope(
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
      ],
      child: MaterialApp.router(routerConfig: router),
    );
  }

  testWidgets('overlay rail expands on DPAD-LEFT and collapses on DPAD-RIGHT',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home:card0');
    // Labels are hidden when collapsed.
    expect(find.text('Switch Profiles'), findsNothing);
    expect(find.text('Home'), findsNothing);

    // DPAD-LEFT from leftmost card opens expanded sidebar on active item (Home).
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();

    expect(FocusManager.instance.primaryFocus?.debugLabel, 'rail:/home');
    expect(find.text('Switch Profiles'), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);
    expect(find.text('Shows'), findsOneWidget);
    expect(find.text('Movies'), findsOneWidget);
    expect(find.text('Settings'), findsOneWidget);
    expect(find.text('Exit App'), findsOneWidget);

    // DPAD-UP moves to Search, then UP again moves to Profile Switcher.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'rail:/search');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'rail:__profile__');

    // Escape collapses rail back to remembered content focus.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(FocusManager.instance.primaryFocus?.debugLabel, 'home:card0');
    expect(find.text('Home'), findsNothing);
  });

  testWidgets('rail navigation activates Shows route with type=tv',
      (tester) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    // Move down from Home -> Shows.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'rail:/tv/discover?type=tv',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(find.text('Discover:tv'), findsOneWidget);
  });
}
