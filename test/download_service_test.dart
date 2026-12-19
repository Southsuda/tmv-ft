import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/data/models/download_item.dart';
import 'package:tmovies_flutter/services/download_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DownloadService', () {
    late DownloadService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      service = await DownloadService.create();
    });

    test('initial state has empty downloads', () {
      expect(service.currentDownloads, isEmpty);
      expect(service.isDownloaded(123), isFalse);
    });

    test('adds and retrieves downloaded movie item', () async {
      const item = DownloadedItem(
        id: 'movie_123',
        tmdbId: 123,
        mediaType: 'movie',
        title: 'Inception',
        posterPath: '/path.jpg',
        downloadedAt: 1000,
        quality: '1080p',
      );

      await service.addDownload(item);

      expect(service.currentDownloads.length, 1);
      expect(service.currentDownloads.first.title, 'Inception');
      expect(service.isDownloaded(123), isTrue);
    });

    test('adds and retrieves downloaded TV episode item', () async {
      const item = DownloadedItem(
        id: 'tv_456_1_2',
        tmdbId: 456,
        mediaType: 'tv',
        title: 'Bones',
        season: 1,
        episode: 2,
        episodeTitle: 'The Man in the SUV',
        downloadedAt: 2000,
      );

      await service.addDownload(item);

      expect(service.currentDownloads.length, 1);
      expect(service.isDownloaded(456, season: 1, episode: 2), isTrue);
      expect(service.isDownloaded(456, season: 1, episode: 3), isFalse);
      expect(service.currentDownloads.first.displaySubtitle, 'S1:E2 "The Man in the SUV"');
    });

    test('removes downloaded item', () async {
      const item = DownloadedItem(
        id: 'movie_789',
        tmdbId: 789,
        mediaType: 'movie',
        title: 'Get Smart',
        downloadedAt: 3000,
      );

      await service.addDownload(item);
      expect(service.currentDownloads.length, 1);

      await service.removeDownload('movie_789');
      expect(service.currentDownloads, isEmpty);
      expect(service.isDownloaded(789), isFalse);
    });
  });
}
