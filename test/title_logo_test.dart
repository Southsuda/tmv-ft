import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/shared/widgets.dart';

void main() {
  testWidgets('renders the title text when the title has no logo',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          titleLogoProvider.overrideWith(
            (ref, key) => Future<String?>.value(null),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: TitleLogo(
              id: 1,
              type: 'movie',
              fallback: Text('Plain Title'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Plain Title'), findsOneWidget);
  });

  testWidgets('drops the fallback once a logo resolves', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          titleLogoProvider.overrideWith(
            (ref, key) => Future<String?>.value('/poster.png'),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: TitleLogo(
              id: 2,
              type: 'tv',
              fallback: Text('Plain Title'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Plain Title'), findsNothing);
    expect(find.byType(Image), findsWidgets);
  });
}
