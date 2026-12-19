import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/services/download_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DownloadedItem & DownloadService', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    test('serialization round trip retains all torrent & download properties', () {
      final item = DownloadedItem(
        id: 'tv_12345_1_2',
        tmdbId: 12345,
        mediaType: 'tv',
        title: 'Stranger Things',
        posterPath: '/path/poster.jpg',
        season: 1,
        episode: 2,
        episodeTitle: 'Chapter Two',
        downloadedAt: 1700000000,
        quality: '1080p',
        fileSizeLabel: '1.45 GB',
        torrentHash: 'abcdef0123456789',
        magnetUri: 'magnet:?xt=urn:btih:abcdef0123456789',
        localFilePath: '/storage/downloads/tv_12345_1_2.mkv',
        totalBytes: 1500000000,
        downloadedBytes: 750000000,
        downloadSpeed: 2500000.0,
        peers: 14,
        status: 'downloading',
      );

      final json = item.toJson();
      final fromJson = DownloadedItem.fromJson(json);

      expect(fromJson.id, item.id);
      expect(fromJson.tmdbId, item.tmdbId);
      expect(fromJson.mediaType, 'tv');
      expect(fromJson.title, 'Stranger Things');
      expect(fromJson.season, 1);
      expect(fromJson.episode, 2);
      expect(fromJson.episodeTitle, 'Chapter Two');
      expect(fromJson.displaySubtitle, 'S1:E2 "Chapter Two"');
      expect(fromJson.torrentHash, 'abcdef0123456789');
      expect(fromJson.magnetUri, item.magnetUri);
      expect(fromJson.localFilePath, '/storage/downloads/tv_12345_1_2.mkv');
      expect(fromJson.totalBytes, 1500000000);
      expect(fromJson.downloadedBytes, 750000000);
      expect(fromJson.downloadSpeed, 2500000.0);
      expect(fromJson.peers, 14);
      expect(fromJson.status, 'downloading');
      expect(fromJson.progress, 0.5);
      expect(fromJson.isDownloading, isTrue);
      expect(fromJson.isCompleted, isFalse);
    });

    test('DownloadService loads active downloads as paused upon app restart', () async {
      final prefs = await SharedPreferences.getInstance();
      final item = DownloadedItem(
        id: 'movie_999',
        tmdbId: 999,
        mediaType: 'movie',
        title: 'Interstellar',
        downloadedAt: 1700000000,
        status: 'downloading',
        downloadSpeed: 5000000,
        peers: 20,
      );

      final service = DownloadService(prefs);
      await service.addDownload(item);

      // Reload service with same prefs
      final reloadedService = DownloadService(prefs);
      final loadedItems = reloadedService.currentDownloads;

      expect(loadedItems.length, 1);
      expect(loadedItems.first.id, 'movie_999');
      // Must be safely paused on cold start
      expect(loadedItems.first.status, 'paused');
      expect(loadedItems.first.downloadSpeed, 0);
      expect(loadedItems.first.peers, 0);
    });

    test('isDownloaded properly checks movie and TV episode existence', () async {
      final prefs = await SharedPreferences.getInstance();
      final service = DownloadService(prefs);

      await service.addDownload(DownloadedItem(
        id: 'movie_100',
        tmdbId: 100,
        mediaType: 'movie',
        title: 'Inception',
        downloadedAt: 1700000000,
      ));

      await service.addDownload(DownloadedItem(
        id: 'tv_200_1_1',
        tmdbId: 200,
        mediaType: 'tv',
        title: 'Dark',
        season: 1,
        episode: 1,
        downloadedAt: 1700000000,
      ));

      expect(service.isDownloaded(100), isTrue);
      expect(service.isDownloaded(101), isFalse);
      expect(service.isDownloaded(200, season: 1, episode: 1), isTrue);
      expect(service.isDownloaded(200, season: 1, episode: 2), isFalse);
    });
  });
}
