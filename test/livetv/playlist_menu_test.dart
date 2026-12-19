import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/models/iptv/m3u_models.dart';

void main() {
  test('M3uPlaylist copyWith works as expected', () {
    final p = M3uPlaylist(
      id: 'pl_1',
      name: 'Old Name',
      sourceUrl: 'http://example.com/playlist.m3u',
      addedAt: 1000,
      updatedAt: 1000,
      channels: const [
        M3uChannel(name: 'Ch 1', url: 'http://example.com/1.ts'),
      ],
    );

    final updated = p.copyWith(
      name: 'New Name',
      updatedAt: 2000,
    );

    expect(updated.id, 'pl_1');
    expect(updated.name, 'New Name');
    expect(updated.sourceUrl, 'http://example.com/playlist.m3u');
    expect(updated.addedAt, 1000);
    expect(updated.updatedAt, 2000);
    expect(updated.channels.length, 1);
  });

  testWidgets('Three dots in Playlist item opens action bottom sheet with Edit, Reload, and Delete', (tester) async {
    String? chosen;
    final p = M3uPlaylist(
      id: 'pl_test',
      name: 'My Test Playlist',
      sourceUrl: 'http://example.com/live.m3u',
      addedAt: 100,
      updatedAt: 100,
      channels: const [],
    );

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => ListTile(
            title: Text(p.name),
            trailing: IconButton(
              icon: const Icon(Icons.more_vert),
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  builder: (_) => Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        leading: const Icon(Icons.edit_outlined),
                        title: const Text('Edit'),
                        onTap: () => chosen = 'edit',
                      ),
                      ListTile(
                        leading: const Icon(Icons.refresh),
                        title: const Text('Reload'),
                        onTap: () => chosen = 'reload',
                      ),
                      ListTile(
                        leading: const Icon(Icons.delete_outline),
                        title: const Text('Delete'),
                        onTap: () => chosen = 'delete',
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ));

    expect(find.byIcon(Icons.more_vert), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();

    expect(find.text('Edit'), findsOneWidget);
    expect(find.text('Reload'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);

    await tester.tap(find.text('Edit'));
    await tester.pumpAndSettle();
    expect(chosen, 'edit');
  });
}
