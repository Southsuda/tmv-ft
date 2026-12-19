import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/data/download/vidvault_client.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/services/download_coordinator.dart';
import 'package:tmovies_flutter/services/download_service.dart';
import 'package:tmovies_flutter/services/http_download_manager.dart';
import 'package:tmovies_flutter/services/torrent_download_manager.dart';

class _NoopClient extends VidVaultClient {
  @override
  Future<Uri> resolveDownloadUrl({
    required int tmdbId,
    required String type,
    required String quality,
    int? season,
    int? episode,
  }) async => Uri.parse('https://example.test/d/x.mkv');
}

DownloadedItem _item({
  required String id,
  required String mediaType,
  int tmdbId = 1,
  int? season,
  int? episode,
  String? torrentHash,
  String status = 'completed',
  String? localFilePath,
}) => DownloadedItem(
  id: id,
  tmdbId: tmdbId,
  mediaType: mediaType,
  title: 'Test',
  season: season,
  episode: episode,
  downloadedAt: 1,
  quality: '1080p',
  torrentHash: torrentHash,
  sourceUrl: torrentHash == null ? 'https://example.test/d/x.mkv' : null,
  sourceProvider: torrentHash == null ? 'vidvault' : null,
  status: status,
  localFilePath: localFilePath,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DownloadService service;
  late DownloadCoordinator coordinator;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    service = await DownloadService.create();
    coordinator = DownloadCoordinator(
      downloadService: service,
      torrent: TorrentDownloadManager(downloadService: service),
      http: HttpDownloadManager(
        downloadService: service,
        client: _NoopClient(),
        directoryProvider: () async => Directory.systemTemp,
      ),
    );
  });

  tearDown(() {
    service.dispose();
  });

  test('buildId matches the torrent id scheme', () {
    expect(
      DownloadCoordinator.buildId(tmdbId: 7, mediaType: 'movie'),
      'movie_7',
    );
    expect(
      DownloadCoordinator.buildId(
        tmdbId: 7,
        mediaType: 'tv',
        season: 2,
        episode: 3,
      ),
      'tv_7_2_3',
    );
  });

  test('one copy is visible across direct and torrent sources', () async {
    await service.addDownload(
      _item(id: 'movie_1', mediaType: 'movie', torrentHash: 'abc'),
    );
    final found = coordinator.existingFor(tmdbId: 1, mediaType: 'movie');
    expect(found, isNotNull);
    expect(found!.torrentHash, 'abc');
    expect(coordinator.existingFor(tmdbId: 1, mediaType: 'movie'), isNotNull);

    await service.addDownload(
      _item(id: 'tv_1_2_3', mediaType: 'tv', season: 2, episode: 3),
    );
    expect(
      coordinator.existingFor(
        tmdbId: 1,
        mediaType: 'tv',
        season: 2,
        episode: 3,
      ),
      isNotNull,
    );
    expect(
      coordinator.existingFor(
        tmdbId: 1,
        mediaType: 'tv',
        season: 2,
        episode: 4,
      ),
      isNull,
    );
  });

  test('completed local path is exposed for offline playback', () async {
    final dir = await Directory.systemTemp.createTemp('tmv_coord_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/tv_1_2_3.mkv')
      ..writeAsBytesSync([1, 2, 3, 4]);

    await service.addDownload(
      _item(
        id: 'tv_1_2_3',
        mediaType: 'tv',
        season: 2,
        episode: 3,
        localFilePath: file.path,
      ),
    );

    expect(
      coordinator.completedLocalPathFor(
        tmdbId: 1,
        mediaType: 'tv',
        season: 2,
        episode: 3,
      ),
      file.path,
    );
    expect(
      coordinator.completedLocalPathFor(
        tmdbId: 1,
        mediaType: 'tv',
        season: 2,
        episode: 4,
      ),
      isNull,
    );
  });

  test('a paused copy does not count as offline playback', () async {
    final dir = await Directory.systemTemp.createTemp('tmv_coord_paused_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/movie_1.mkv')
      ..writeAsBytesSync([1, 2, 3, 4]);

    await service.addDownload(
      _item(
        id: 'movie_1',
        mediaType: 'movie',
        status: 'paused',
        localFilePath: file.path,
      ),
    );

    expect(
      coordinator.completedLocalPathFor(tmdbId: 1, mediaType: 'movie'),
      isNull,
    );
  });

  test('source label and direct detection', () {
    final direct = _item(id: 'movie_1', mediaType: 'movie');
    final torrent = _item(id: 'movie_2', mediaType: 'movie', torrentHash: 'x');

    expect(DownloadCoordinator.isDirect(direct), isTrue);
    expect(DownloadCoordinator.isDirect(torrent), isFalse);
    expect(DownloadCoordinator.sourceLabel(direct), 'VidVault');
    expect(DownloadCoordinator.sourceLabel(torrent), 'Torrent');
  });

  test('pause routes to the right transport without an active task', () async {
    final direct = _item(
      id: 'movie_1',
      mediaType: 'movie',
      status: 'downloading',
    );
    final torrent = _item(
      id: 'movie_2',
      mediaType: 'movie',
      torrentHash: 'abc',
    );
    await service.addDownload(direct);
    await service.addDownload(torrent);

    await coordinator.pause(
      service.currentDownloads.firstWhere((e) => e.id == 'movie_1'),
    );
    await coordinator.pause(
      service.currentDownloads.firstWhere((e) => e.id == 'movie_2'),
    );

    for (final item in service.currentDownloads) {
      expect(item.status, 'paused');
    }
  });

  test('serialization keeps the direct-download fields', () {
    final item = _item(
      id: 'movie_1',
      mediaType: 'movie',
    ).copyWith(etag: '"abc-10"', integrity: 'ok');
    final restored = DownloadedItem.fromJson(item.toJson());

    expect(restored.sourceUrl, item.sourceUrl);
    expect(restored.sourceProvider, 'vidvault');
    expect(restored.etag, '"abc-10"');
    expect(restored.integrity, 'ok');
    expect(restored.isDirect, isTrue);
  });
}
