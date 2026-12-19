import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/vidlink_scraper.dart';

void main() {
  group('parseVidlinkStream', () {
    test('playlist first, then qualities in ladder order', () {
      final renditions = parseVidlinkStream({
        'playlist': 'https://cdn/x/master.m3u8',
        'type': 'hls',
        'playbackMetadata': {
          'resolutions': [720]
        },
        'qualities': {
          '480': {'url': 'https://cdn/x/480.mp4', 'type': 'mp4'},
          '1080': {'url': 'https://cdn/x/1080.mp4', 'type': 'mp4'},
        },
      });
      expect(renditions.map((r) => r.url), [
        'https://cdn/x/master.m3u8',
        'https://cdn/x/1080.mp4',
        'https://cdn/x/480.mp4',
      ]);
      expect(renditions.first.quality, contains('720p'));
      expect(renditions[1].headers, {'User-Agent': 'libmpv'});
    });

    test('dash playlist is labelled, file urls keep the ladder', () {
      final renditions = parseVidlinkStream({
        'playlist': 'https://cdn/x/master.mpd',
        'deliveryType': 'dash',
        'qualities': {
          '720': {'url': 'https://cdn/x/720.mp4'},
        },
      });
      expect(renditions.first.kind, 'dash');
      expect(renditions.last.quality, '720p');
    });

    test('junk degrades to empty', () {
      expect(parseVidlinkStream(null), isEmpty);
      expect(parseVidlinkStream('nope'), isEmpty);
      expect(parseVidlinkStream({}), isEmpty);
      expect(
        parseVidlinkStream({'qualities': {'1080': {'url': ''}}}),
        isEmpty,
      );
    });
  });

  group('parseVidlinkAnswer', () {
    test('envelope without a stream is empty', () {
      expect(parseVidlinkAnswer('{}'), isEmpty);
      expect(parseVidlinkAnswer('not json'), isEmpty);
    });

    test('duplicate urls appear once', () {
      final found = parseVidlinkAnswer(
        '{"stream":{"playlist":"https://cdn/x/m.m3u8",'
        '"qualities":{"1080":{"url":"https://cdn/x/m.m3u8"}}}}',
      );
      expect(found.map((s) => s.url), ['https://cdn/x/m.m3u8']);
      expect(found.single.provider, 'VidLink');
    });
  });
}
