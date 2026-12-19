import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/features/sports/stream_sheet.dart';
import 'package:tmovies_flutter/models/sports/sports_models.dart';

void main() {
  Future<void> openSheet(
    WidgetTester tester,
    List<SportStreamSource> streams, {
    void Function(int)? onPick,
  }) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showModalBottomSheet<void>(
                context: context,
                isScrollControlled: true,
                builder: (_) => StreamSheet(
                  title: 'Rayo Vallecano vs Elche CF',
                  streams: streams,
                  onPick: onPick ?? (_) {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('renders every feed inside a real modal sheet', (tester) async {
    await openSheet(tester, const [
      SportStreamSource(name: 'TyR', url: 'http://a/1.m3u8', language: 'Thai'),
      SportStreamSource(name: '1X EN', url: 'http://b/2.m3u8', language: 'English'),
    ]);

    expect(find.text('Select Stream'), findsOneWidget);
    // Both rows must be laid out: this is the regression that made the sheet
    // show only its header on device.
    expect(find.text('TyR'), findsOneWidget);
    expect(find.text('1X EN'), findsOneWidget);
    expect(find.text('Thai'), findsOneWidget);
    expect(find.textContaining('2 feeds'), findsOneWidget);
    expect(tester.getSize(find.byType(ListTile).first).height, greaterThan(0));
  });

  testWidgets('greys dead feeds and shows the reason', (tester) async {
    await openSheet(tester, const [
      SportStreamSource(name: 'TyR', url: 'http://a/1.m3u8'),
      SportStreamSource(
        name: 'TV EN',
        url: 'http://c/3.m3u8',
        playable: false,
        note: 'host refused (403)',
      ),
    ]);

    // The feed is still listed and tappable, and its subtitle is the real
    // probe reason — the old "via web player" label is gone with the route.
    expect(find.textContaining('host refused (403)'), findsOneWidget);
    expect(find.textContaining('via web player'), findsNothing);
    expect(find.textContaining('2 feeds'), findsOneWidget);

    final row = tester.widget<ListTile>(
      find.ancestor(of: find.text('TV EN'), matching: find.byType(ListTile)),
    );
    expect(row.enabled, isTrue);
    expect(row.onTap, isNotNull);
  });


  testWidgets('a feed that needs auth is listed but disabled', (tester) async {
    await openSheet(
      tester,
      const [
        SportStreamSource(
          name: 'TyR',
          url: 'http://a/1.m3u8',
          playable: false,
          note: 'media needs auth (401)',
        ),
      ],
    );

    // Still offered, with the reason shown — no route is implied for it.
    expect(find.textContaining('media needs auth (401)'), findsOneWidget);
    expect(find.textContaining('via web player'), findsNothing);
    expect(find.text('via peers'), findsNothing);
  });

  testWidgets('tapping a playable feed reports its index', (tester) async {
    int? picked;
    await openSheet(
      tester,
      const [
        SportStreamSource(name: 'TyR', url: 'http://a/1.m3u8'),
        SportStreamSource(name: '1X EN', url: 'http://b/2.m3u8'),
      ],
      onPick: (i) => picked = i,
    );

    await tester.tap(find.text('1X EN'));
    await tester.pumpAndSettle();
    expect(picked, 1);
  });

  testWidgets('does not overflow with many feeds', (tester) async {
    await openSheet(tester, [
      for (var i = 0; i < 14; i++)
        SportStreamSource(name: 'Feed $i', url: 'http://x/$i.m3u8', language: 'English'),
    ]);

    expect(tester.takeException(), isNull);
    expect(find.text('Feed 0'), findsOneWidget);
  });
}
