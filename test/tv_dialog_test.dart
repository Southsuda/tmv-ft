import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/shared/tv_widgets.dart';

/// Dialogs are the TV replacement for every bottom sheet, so "does it open with
/// something focused" is a load-bearing property, not a nicety: with no focus,
/// OK goes nowhere and the remote looks broken. Found on device — the sports
/// feed picker opened with nothing selected and ignored OK entirely.
void main() {
  Widget host(Widget child) => MaterialApp(
        home: Scaffold(body: Builder(builder: (_) => child)),
      );

  testWidgets('choice dialog focuses the selected choice', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(host(Builder(builder: (c) {
      ctx = c;
      return const SizedBox.expand();
    })));
    await tester.pumpAndSettle();

    showTvChoiceDialog<String>(
      ctx,
      title: 'Pick',
      choices: const [
        TvChoice(label: 'A', value: 'a'),
        TvChoice(label: 'B', value: 'b', selected: true),
        TvChoice(label: 'C', value: 'c'),
      ],
    );
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'choice:B');
  });

  testWidgets('choice dialog with nothing selected focuses the first enabled one',
      (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(host(Builder(builder: (c) {
      ctx = c;
      return const SizedBox.expand();
    })));
    await tester.pumpAndSettle();

    showTvChoiceDialog<String>(
      ctx,
      title: 'Pick',
      choices: const [
        TvChoice(label: 'off', value: 'x', enabled: false),
        TvChoice(label: 'first', value: 'a'),
        TvChoice(label: 'second', value: 'b'),
      ],
    );
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'choice:first');
  });

  testWidgets('action dialog focuses the first action when none asks for it',
      (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(host(Builder(builder: (c) {
      ctx = c;
      return const SizedBox.expand();
    })));
    await tester.pumpAndSettle();

    showTvDialog<bool>(
      ctx,
      title: 'Sure?',
      actions: const [
        TvDialogAction(label: 'No', value: false),
        TvDialogAction(label: 'Yes', value: true),
      ],
    );
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'dialog:No');
  });

  testWidgets('an explicit autofocus still wins', (tester) async {
    late BuildContext ctx;
    await tester.pumpWidget(host(Builder(builder: (c) {
      ctx = c;
      return const SizedBox.expand();
    })));
    await tester.pumpAndSettle();

    showTvDialog<bool>(
      ctx,
      title: 'Sure?',
      actions: const [
        TvDialogAction(label: 'No', value: false),
        TvDialogAction(label: 'Yes', value: true, autofocus: true),
      ],
    );
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'dialog:Yes');
  });
}
