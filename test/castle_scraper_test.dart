import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/castle_scraper.dart';

void main() {
  group('deriveCastleKey', () {
    test('always yields 16 bytes', () {
      // "c2VjcmV0" is base64 for "secret".
      final key = deriveCastleKey('c2VjcmV0');
      expect(key, hasLength(16));
      expect(key.sublist(0, 6), [115, 101, 99, 114, 101, 116]);
    });

    test('short material pads without crashing', () {
      expect(deriveCastleKey('QQ'), hasLength(16));
    });
  });

  group('dataBlock', () {
    test('unwraps the data envelope or passes maps through', () {
      expect(dataBlock({'data': {'rows': []}})['rows'], isEmpty);
      expect(dataBlock({'rows': [1]})['rows'], [1]);
      expect(dataBlock('junk'), isEmpty);
    });
  });

  group('pickCastleMovie', () {
    const rows = [
      {'id': 11, 'title': 'Some Other Film'},
      {'id': 22, 'title': 'The Matrix Reloaded'},
      {'redirectId': 'xy-9', 'title': 'Matrix, The'},
    ];

    test('contains-match wins over the first row', () {
      expect(pickCastleMovie(rows, title: 'The Matrix'), '22');
    });

    test('no match falls back to the first row with an id', () {
      expect(pickCastleMovie(rows, title: 'zzz no such film'), '11');
    });

    test('empty rows are empty', () {
      expect(pickCastleMovie([], title: 'The Matrix'), isEmpty);
    });
  });

  group('castleQualityValue', () {
    test('prefixes strip before the number', () {
      expect(castleQualityValue('FHD 1080p'), 1080);
      expect(castleQualityValue('HD 720p'), 720);
      expect(castleQualityValue('4K'), 2160);
      expect(castleQualityValue('SD 480p'), 480);
      expect(castleQualityValue(null), 0);
      expect(castleQualityValue(''), 0);
    });
  });

  group('processCastleVideos', () {
    test('videos list flattens with per-row quality', () {
      final videos = processCastleVideos(
        {
          'videoUrl': 'https://cdn/x/fallback.mp4',
          'videos': [
            {
              'url': 'https://cdn/x/a.m3u8',
              'resolutionDescription': 'FHD 1080p',
            },
            {'url': 'https://cdn/x/b.mp4', 'resolution': 720},
          ],
        },
        '[English]',
        audio: 'English',
      );
      expect(videos, hasLength(2));
      expect(videos[0].quality, '1080p');
      expect(videos[0].audio, 'English');
      expect(videos[1].url, 'https://cdn/x/b.mp4');
    });

    test('missing videos list falls back to the single url', () {
      final videos = processCastleVideos(
        {'videoUrl': 'https://cdn/x/only.mp4'},
        '[Shared]',
      );
      expect(videos.single.url, 'https://cdn/x/only.mp4');
    });

    test('no video url is empty', () {
      expect(processCastleVideos({}, '[x]'), isEmpty);
      expect(processCastleVideos({'videoUrl': ''}, '[x]'), isEmpty);
    });
  });
}
