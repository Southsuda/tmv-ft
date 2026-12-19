import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/app/theme.dart';

void main() {
  testWidgets('SmoothPageTransitionsBuilder executes transitions smoothly', (tester) async {
    final theme = buildTheme();
    await tester.pumpWidget(MaterialApp(
      theme: theme,
      home: Scaffold(
        body: Builder(
          builder: (context) => ElevatedButton(
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const Scaffold(body: Text('Second Screen')),
                ),
              );
            },
            child: const Text('Go Next'),
          ),
        ),
      ),
    ));

    expect(find.text('Go Next'), findsOneWidget);
    await tester.tap(find.text('Go Next'));
    await tester.pump(); // Start transition
    await tester.pump(const Duration(milliseconds: 150)); // Mid transition
    expect(find.text('Second Screen'), findsOneWidget);
    await tester.pumpAndSettle(); // End transition
    expect(find.text('Second Screen'), findsOneWidget);
  });
}
