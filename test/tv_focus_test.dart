import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/shared/tv_widgets.dart';

/// Focus is the TV port's whole input model, so it is tested as a widget rather
/// than assumed. These cases exist because the first AVD run showed focus that
/// would move down a rail but never sideways into the navigation rail — a bug no
/// log line could explain and no unit test of a pure function could catch.
void main() {
  Widget harness({Key? key}) {
    return MaterialApp(
      home: FocusTraversalGroup(
        policy: ReadingOrderTraversalPolicy(),
        child: Scaffold(
          body: Row(
            children: [
              // A rail: three vertical entries on the left.
              SizedBox(
                width: 88,
                child: Column(
                  children: [
                    TvFocusable(
                      focusId: 'rail:A',
                      autofocus: true,
                      onSelect: () {},
                      child: const SizedBox(width: 72, height: 64),
                    ),
                    TvFocusable(
                      focusId: 'rail:B',
                      onSelect: () {},
                      child: const SizedBox(width: 72, height: 64),
                    ),
                    TvFocusable(
                      focusId: 'rail:C',
                      onSelect: () {},
                      child: const SizedBox(width: 72, height: 64),
                    ),
                  ],
                ),
              ),
              // Content: a horizontal strip on the right.
              Expanded(
                child: Column(
                  children: [
                    TvFocusable(
                      focusId: 'content:1',
                      onSelect: () {},
                      child: const SizedBox(width: 200, height: 60),
                    ),
                    TvFocusable(
                      focusId: 'content:2',
                      onSelect: () {},
                      child: const SizedBox(width: 200, height: 60),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  FocusNode focused() => FocusManager.instance.primaryFocus!;

  testWidgets('autofocus lands on the first rail entry', (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    expect(focused().debugLabel, 'rail:A');
  });

  testWidgets('TAB walks the traversal order and visits both sides',
      (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    final seen = <String?>[focused().debugLabel];
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pumpAndSettle();
      seen.add(focused().debugLabel);
    }
    expect(seen, contains('content:1'));
  });

  testWidgets('DPAD-DOWN moves between rail entries', (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(focused().debugLabel, 'rail:B');
  });

  testWidgets('DPAD-RIGHT crosses from the rail into the content',
      (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focused().debugLabel, startsWith('content:'));
  });

  testWidgets('DPAD-LEFT crosses from the content back into the rail',
      (tester) async {
    await tester.pumpWidget(harness());
    await tester.pumpAndSettle();
    // Walk right into the content first…
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(focused().debugLabel, startsWith('content:'));
    // …then LEFT has to come back, which is the case the AVD failed.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(focused().debugLabel, startsWith('rail:'));
  });

  testWidgets('OK (select) activates the focused widget', (tester) async {
    var hits = 0;
    await tester.pumpWidget(MaterialApp(
      home: FocusTraversalGroup(
        child: Scaffold(
          body: TvFocusable(
            focusId: 'only',
            autofocus: true,
            onSelect: () => hits++,
            child: const Text('press me'),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pumpAndSettle();
    expect(hits, 1, reason: 'DPAD_CENTER must reach onSelect');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(hits, 2, reason: 'ENTER must reach onSelect as well');
  });
}
