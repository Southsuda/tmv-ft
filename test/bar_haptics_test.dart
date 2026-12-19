import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/app/widgets/glass_bottom_bar.dart';

/// Everything the bar needs, in a place a tap can reach.
Widget harness({
  required bool haptics,
  ValueChanged<int>? onTab,
  VoidCallback? onSearch,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Stack(
        children: [
          // The bar positions itself from the bottom of its stack.
          Align(
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              height: 120,
              child: GlassBottomBar(
                haptics: haptics,
                selectedIndex: 0,
                isSearchSelected: false,
                collapse: const AlwaysStoppedAnimation<double>(0),
                onTabSelected: onTab ?? (_) {},
                onSearchTap: onSearch ?? () {},
                items: const [
                  GlassNavItem(
                      icon: Icons.home_outlined,
                      selectedIcon: Icons.home_rounded,
                      label: 'Home'),
                  GlassNavItem(
                      icon: Icons.live_tv_outlined,
                      selectedIcon: Icons.live_tv_rounded,
                      label: 'Live TV'),
                  GlassNavItem(
                      icon: Icons.movie_outlined,
                      selectedIcon: Icons.movie_rounded,
                      label: 'Movies'),
                  GlassNavItem(
                      icon: Icons.person_outline,
                      selectedIcon: Icons.person_rounded,
                      label: 'Profile'),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// Counts `HapticFeedback.vibrate` calls on the platform channel, which is
/// exactly what `HapticFeedback.selectionClick()` sends.
List<String> captureHaptics(WidgetTester tester) {
  final calls = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'HapticFeedback.vibrate') calls.add('${call.arguments}');
      return null;
    },
  );
  addTearDown(() => tester.binding.defaultBinaryMessenger
      .setMockMethodCallHandler(SystemChannels.platform, null));
  return calls;
}

void main() {
  testWidgets('with haptics on, a tab tap and the search button buzz',
      (tester) async {
    final calls = captureHaptics(tester);
    var tabs = 0;
    await tester.pumpWidget(harness(haptics: true, onTab: (_) => tabs++));

    await tester.tap(find.byIcon(Icons.live_tv_outlined));
    await tester.pumpAndSettle();
    expect(tabs, 1);
    expect(calls, hasLength(1));

    await tester.tap(find.byIcon(Icons.search_rounded));
    await tester.pumpAndSettle();
    expect(calls, hasLength(2));
  });

  testWidgets('with haptics off, taps still work but nothing vibrates',
      (tester) async {
    final calls = captureHaptics(tester);
    var tabs = 0;
    var searches = 0;
    await tester.pumpWidget(harness(
      haptics: false,
      onTab: (_) => tabs++,
      onSearch: () => searches++,
    ));

    await tester.tap(find.byIcon(Icons.live_tv_outlined));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded));
    await tester.pumpAndSettle();

    expect(tabs, 1);
    expect(searches, 1);
    expect(calls, isEmpty);
  });

  testWidgets('tapping the already-selected tab neither navigates nor buzzes',
      (tester) async {
    final calls = captureHaptics(tester);
    var tabs = 0;
    await tester.pumpWidget(harness(haptics: true, onTab: (_) => tabs++));

    await tester.tap(find.byIcon(Icons.home_rounded));
    await tester.pumpAndSettle();
    expect(tabs, 0);
    expect(calls, isEmpty);
  });
}
