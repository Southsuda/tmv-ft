import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/app/widgets/bar_collapse.dart';

void main() {
  testWidgets('needs 24 dp of travel before it collapses', (tester) async {
    final c = BarCollapseController(vsync: const TestVSync());
    addTearDown(c.dispose);

    c.nudge(-12);
    c.nudge(-11); // 23 dp, one short
    await tester.pumpAndSettle();
    expect(c.expanded, 0);

    c.nudge(-2); // 25 dp
    await tester.pumpAndSettle();
    expect(c.expanded, closeTo(1, 0.02));
  });

  testWidgets('travel back the other way expands again', (tester) async {
    final c = BarCollapseController(vsync: const TestVSync());
    addTearDown(c.dispose);

    c.nudge(-30);
    await tester.pumpAndSettle();
    expect(c.isCollapsed, isTrue);

    c.nudge(25);
    await tester.pumpAndSettle();
    expect(c.expanded, closeTo(0, 0.02));
  });

  testWidgets('a jittery finger does not flicker the bar', (tester) async {
    final c = BarCollapseController(vsync: const TestVSync());
    addTearDown(c.dispose);

    for (var i = 0; i < 5; i++) {
      c.nudge(-14);
      c.nudge(14);
    }
    await tester.pumpAndSettle();
    expect(c.expanded, 0);
  });

  testWidgets('expandNow restores an already collapsed bar', (tester) async {
    final c = BarCollapseController(vsync: const TestVSync());
    addTearDown(c.dispose);

    c.nudge(-30);
    await tester.pumpAndSettle();
    expect(c.isCollapsed, isTrue);

    c.expandNow();
    await tester.pumpAndSettle();
    expect(c.expanded, closeTo(0, 0.02));
  });

  testWidgets('dragging further once collapsed is a no-op', (tester) async {
    final c = BarCollapseController(vsync: const TestVSync());
    addTearDown(c.dispose);

    c.nudge(-30);
    await tester.pumpAndSettle();
    c.nudge(-100);
    await tester.pumpAndSettle();
    expect(c.expanded, closeTo(1, 0.02));
  });
}
