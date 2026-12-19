import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/debrid/release_info.dart';
import 'package:tmovies_flutter/core/debrid/resolver_client.dart';
import 'package:tmovies_flutter/core/debrid/resolver_gate.dart';
import 'package:tmovies_flutter/core/debrid/source_config.dart';
import 'package:tmovies_flutter/core/providers.dart';
import 'package:tmovies_flutter/data/download/makima_client.dart';
import 'package:tmovies_flutter/data/download/mirror_download_source.dart';
import 'package:tmovies_flutter/data/download/resolver_download_source.dart';
import 'package:tmovies_flutter/data/download/vidvault_client.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/features/downloads/direct_download_sheet.dart';
import 'package:tmovies_flutter/services/download_coordinator.dart';
import 'package:tmovies_flutter/services/download_service.dart';
import 'package:tmovies_flutter/services/http_download_manager.dart';
import 'package:tmovies_flutter/services/torrent_download_manager.dart';

class _FakeClient extends VidVaultClient {
  _FakeClient(this.qualities);

  final List<VidVaultQuality> qualities;

  @override
  Future<List<VidVaultQuality>> listQualities({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async =>
      qualities;
}

class _NoopResolverClient extends ResolverClient {
  @override
  Future<List<ResolverStream>> resolve(
          SourceConfig config, String path) async =>
      const [];
}

class _FakeResolverSource extends ResolverDownloadSource {
  _FakeResolverSource(this.releases)
      : super(
          gate: ResolverGate(client: _NoopResolverClient()),
          config: () async => SourceConfig.defaults,
        );

  final List<ResolverRelease> releases;

  @override
  Future<List<ResolverRelease>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
    bool forceRefresh = false,
  }) async =>
      releases;
}

class _FakeMirrorSource extends MirrorDownloadSource {
  _FakeMirrorSource(this.releases)
      : super(client: MakimaClient(), resolvers: const []);

  final List<MirrorRelease> releases;

  @override
  Future<List<MirrorRelease>> list({
    required int tmdbId,
    required String type,
    int? season,
    int? episode,
  }) async =>
      releases;
}

MirrorRelease _mirror() => MirrorRelease(
      label: 'Moviesdrive 1080p x264 [4.25 GB]',
      pageUrl: 'https://hubcloud.pw/drive/abc',
      provider: 'hubcloud',
      info: const ReleaseInfo(height: 1080, sizeMb: 4352, codec: 'h264'),
      quality: '1080p',
      sizeLabel: '4.25 GB',
    );

ResolverRelease _release({
  required String title,
  required int height,
  required int sizeMb,
}) {
  final stream = ResolverStream(
    title: title,
    url: 'https://pool.example/d/${title.hashCode}',
  );
  final info = ReleaseInfo(
    height: height,
    sizeMb: sizeMb,
    codec: 'hevc',
  );
  return ResolverRelease(
    stream: stream,
    info: info,
    quality: '${height}p',
    sizeLabel: '${(sizeMb / 1024).toStringAsFixed(1)} GB',
    title: title,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<DownloadService> makeService() async {
    SharedPreferences.setMockInitialValues({});
    return DownloadService.create();
  }

  Widget harness({
    required List<VidVaultQuality> qualities,
    required DownloadService service,
    List<ResolverRelease> resolverReleases = const [],
    List<MirrorRelease> mirrorReleases = const [],
  }) {
    final client = _FakeClient(qualities);
    final coordinator = DownloadCoordinator(
      downloadService: service,
      torrent: TorrentDownloadManager(downloadService: service),
      http: HttpDownloadManager(
        downloadService: service,
        client: client,
        directoryProvider: () async => Directory.systemTemp,
      ),
    );
    return ProviderScope(
      overrides: [
        downloadServiceProvider.overrideWithValue(service),
        vidvaultClientProvider.overrideWithValue(client),
        downloadCoordinatorProvider.overrideWithValue(coordinator),
        resolverDownloadSourceProvider.overrideWithValue(
          _FakeResolverSource(resolverReleases),
        ),
        mirrorDownloadSourceProvider.overrideWithValue(
          _FakeMirrorSource(mirrorReleases),
        ),
        mirrorListLoaderProvider.overrideWithValue(
          (context, tmdbId, itemType, season, episode) async => mirrorReleases,
        ),
      ],
      child: const MaterialApp(
        home: Scaffold(
          body: DirectDownloadSheet(
            itemId: 1,
            itemType: 'movie',
            title: 'Test Movie',
          ),
        ),
      ),
    );
  }

  testWidgets('renders every available quality with its size', (tester) async {
    final service = await makeService();
    addTearDown(service.dispose);

    await tester.pumpWidget(harness(
      service: service,
      qualities: const [
        VidVaultQuality(quality: '360p', sizeLabel: '227.11 MB'),
        VidVaultQuality(quality: '720p', sizeLabel: '385.82 MB'),
        VidVaultQuality(quality: '1080p', sizeLabel: '566.58 MB'),
      ],
    ));
    await tester.pumpAndSettle();

    expect(find.text('360p'), findsOneWidget);
    expect(find.text('720p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('227.11 MB'), findsOneWidget);
    expect(find.text('566.58 MB'), findsOneWidget);
  });

  testWidgets('hides qualities the site has not converted', (tester) async {
    final service = await makeService();
    addTearDown(service.dispose);

    await tester.pumpWidget(harness(
      service: service,
      qualities: const [
        VidVaultQuality(quality: '360p', sizeLabel: '227.11 MB'),
        VidVaultQuality(quality: '1080p', sizeLabel: '566.58 MB'),
      ],
    ));
    await tester.pumpAndSettle();

    expect(find.text('360p'), findsOneWidget);
    expect(find.text('1080p'), findsOneWidget);
    expect(find.text('720p'), findsNothing);
  });

  testWidgets('locks the qualities when a copy already exists', (tester) async {
    final service = await makeService();
    addTearDown(service.dispose);

    await service.addDownload(const DownloadedItem(
      id: 'movie_1',
      tmdbId: 1,
      mediaType: 'movie',
      title: 'Test Movie',
      downloadedAt: 1,
      quality: '720p',
      torrentHash: 'abc',
      status: 'completed',
    ));

    await tester.pumpWidget(harness(
      service: service,
      qualities: const [
        VidVaultQuality(quality: '360p', sizeLabel: '227.11 MB'),
        VidVaultQuality(quality: '1080p', sizeLabel: '566.58 MB'),
      ],
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Torrent'), findsOneWidget);
    expect(find.text('Downloaded'), findsOneWidget);
    expect(find.text('Delete'), findsOneWidget);
    expect(
      find.text('Delete the existing copy to download a different version.'),
      findsOneWidget,
    );

    // Tapping a locked row must not add a second copy.
    await tester.tap(find.byKey(const ValueKey('vidvault-quality-360p')));
    await tester.pumpAndSettle();
    expect(service.currentDownloads.length, 1);
  });

  testWidgets('111477 tab shows all releases and filters by quality',
      (tester) async {
    final service = await makeService();
    addTearDown(service.dispose);

    await tester.pumpWidget(harness(
      service: service,
      qualities: const [],
      resolverReleases: [
        _release(
          title: 'Movie.2024.2160p.HEVC.mkv',
          height: 2160,
          sizeMb: 9000,
        ),
        _release(
          title: 'Movie.2024.1080p.HEVC.mkv',
          height: 1080,
          sizeMb: 2000,
        ),
      ],
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('111477'));
    await tester.pumpAndSettle();

    expect(find.text('Movie.2024.2160p.HEVC.mkv'), findsOneWidget);
    expect(find.text('Movie.2024.1080p.HEVC.mkv'), findsOneWidget);
    expect(find.text('4K Ultra HD'), findsOneWidget);
    expect(find.text('1080p Full HD'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, '1080p'));
    await tester.pumpAndSettle();

    expect(find.text('Movie.2024.2160p.HEVC.mkv'), findsNothing);
    expect(find.text('Movie.2024.1080p.HEVC.mkv'), findsOneWidget);
    expect(find.text('4K Ultra HD'), findsNothing);
    expect(find.text('1080p Full HD'), findsOneWidget);
    expect(find.text('1 of 2 releases'), findsOneWidget);
  });

  testWidgets('Mirrors tab lists verified hosts only', (tester) async {
    final service = await makeService();
    addTearDown(service.dispose);

    await tester.pumpWidget(harness(
      service: service,
      qualities: const [],
      mirrorReleases: [_mirror()],
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Mirrors'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Moviesdrive 1080p'), findsOneWidget);
    expect(find.text('HUBCLOUD'), findsOneWidget);
    expect(find.text('1 of 1 mirrors'), findsOneWidget);
  });
}
