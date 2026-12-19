import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/app/widgets/glass_bottom_bar.dart';

const _items = [
  GlassNavItem(
      icon: Icons.home_outlined, selectedIcon: Icons.home_rounded, label: 'Home'),
  GlassNavItem(
      icon: Icons.live_tv_outlined,
      selectedIcon: Icons.live_tv_rounded,
      label: 'Live TV'),
  GlassNavItem(
      icon: Icons.sports_soccer_outlined,
      selectedIcon: Icons.sports_soccer_rounded,
      label: 'Sports'),
  GlassNavItem(
      icon: Icons.person_outline_rounded,
      selectedIcon: Icons.person_rounded,
      label: 'User'),
];

Future<void> pumpBar(
  WidgetTester tester, {
  required bool isSearchSelected,
  required int selectedIndex,
  required double collapse,
}) async {
  final ctrl = AnimationController(
    vsync: const _TestVSync(),
    value: collapse,
  );
  addTearDown(ctrl.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: const SizedBox.expand(),
        bottomNavigationBar: GlassBottomBar(
          selectedIndex: selectedIndex,
          isSearchSelected: isSearchSelected,
          onTabSelected: (_) {},
          onSearchTap: () {},
          items: _items,
          collapse: ctrl,
        ),
      ),
    ),
  );
  await tester.pump();
}

class _TestVSync implements TickerProvider {
  const _TestVSync();

  @override
  Ticker createTicker(TickerCallback onTick) => Ticker(onTick);
}

void main() {
  testWidgets('collapsed pill on Search shows the Home icon, not an empty circle',
      (tester) async {
    await pumpBar(tester, isSearchSelected: true, selectedIndex: -1, collapse: 1.0);
    expect(find.byIcon(Icons.home_rounded), findsOneWidget);
    // The other tabs are faded out at full collapse.
    expect(find.byIcon(Icons.live_tv_rounded), findsNothing);
  });

  testWidgets('collapsed pill on a tab shows that tab, as before',
      (tester) async {
    await pumpBar(tester, isSearchSelected: false, selectedIndex: 2, collapse: 1.0);
    expect(find.byIcon(Icons.sports_soccer_rounded), findsOneWidget);
    expect(find.byIcon(Icons.home_rounded), findsNothing);
  });
}
