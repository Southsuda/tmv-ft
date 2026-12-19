import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/source_probe.dart';
import 'package:tmovies_flutter/data/scrapers/stream_scraper.dart';
import 'package:tmovies_flutter/features/player/server_picker_sheet.dart';

void main() {
  ScrapedSource src(String provider, String url, String title) =>
      ScrapedSource(provider: provider, title: title, url: url);

  testWidgets('sheet lists every row, alternates included', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            key: const Key('go'),
            builder: (context) => TextButton(
              onPressed: () {
                showServerPickerSheet(
                  context,
                  pool: {
                    'Rive · Mirage': [
                      src('Rive · Mirage', 'https://x/1080.m3u8', '1080p'),
                      src('Rive · Mirage', 'https://x/720.mp4', '720p'),
                    ],
                  },
                  // Both verified: no probe fires, no network in the test.
                  liveUrls: const {
                    'https://x/1080.m3u8',
                    'https://x/720.mp4',
                  },
                  currentUrl: 'https://x/1080.m3u8',
                  probe: SourceProbe(),
                  cityServers: const [
                    CityServerRow(
                        name: 'alpha', available: true, isCurrent: true),
                  ],
                  webSources: const [],
                  torrentReady: false,
                  torrentLabel: '',
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // Both the verified best AND the alternate are listed.
    expect(find.text('Rive · Mirage'), findsWidgets);
    expect(find.text('1080p'), findsWidgets);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('City servers'), findsOneWidget);
    expect(find.text('Alpha'), findsOneWidget);
    // The sheet stays open until a row is picked.
    expect(find.text('Servers'), findsOneWidget);
  });

  testWidgets('tapping an alternate returns its exact url', (tester) async {
    ServerPick? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showServerPickerSheet(
                  context,
                  pool: {
                    'VidLink': [
                      src('VidLink', 'https://y/m.m3u8', 'HLS · 720p'),
                      src('VidLink', 'https://y/f.mp4', 'MP4'),
                    ],
                  },
                  liveUrls: const {
                    'https://y/m.m3u8',
                    'https://y/f.mp4',
                  },
                  currentUrl: 'https://y/m.m3u8',
                  probe: SourceProbe(),
                  cityServers: const [],
                  webSources: const [],
                  torrentReady: false,
                  torrentLabel: '',
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    // The MP4 alternate row (title shown when no badge splits it).
    await tester.tap(find.text('MP4'));
    await tester.pumpAndSettle();
    expect(result, isA<ScrapedPick>());
    expect((result as ScrapedPick).source.url, 'https://y/f.mp4');
  });
}
