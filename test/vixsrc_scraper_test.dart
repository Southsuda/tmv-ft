import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/vixsrc_scraper.dart';

void main() {
  group('extractVixsrcMaster', () {
    test('builds the master url from the embed page parts', () {
      final master = extractVixsrcMaster(
        'masterPlaylist = {params: {'
        "'token': 'abc123', 'expires': '999', }, "
        "url: 'https://vixsrc.to/playlist/214325', }",
      );
      expect(master, isNotNull);
      expect(
        master!.url,
        'https://vixsrc.to/playlist/214325?token=abc123&expires=999&h=1&lang=en',
      );
      expect(master.lang, 'en');
    });

    test('relative playlist urls resolve against the site', () {
      final master = extractVixsrcMaster(
        '{"token":"t","expires":"e","url":"\\/playlist\\/9","lang":"it"}',
      );
      expect(master?.playlist, 'https://vixsrc.to/playlist/9');
      expect(master?.lang, 'it');
    });

    test('missing parts are null, not an error', () {
      expect(extractVixsrcMaster('<html>nope</html>'), isNull);
      expect(extractVixsrcMaster('{"token":"t"}'), isNull);
    });
  });

  group('parseVixsrcAudioTracks', () {
    test('renditions dedupe by rendition id', () {
      const master = '#EXTM3U\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English",LANGUAGE="en",URI="https://x/a"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="English 2",LANGUAGE="en",rendition=en2,URI="https://x/b"\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="audio",NAME="Italiano",LANGUAGE="it",URI="https://x/c"\n';
      final tracks = parseVixsrcAudioTracks(master);
      expect(tracks.map((t) => t.lang), ['en', 'en2', 'it']);
      expect(tracks.map((t) => t.name), ['English', 'English 2', 'Italiano']);
    });

    test('no audio lines is empty', () {
      expect(parseVixsrcAudioTracks('#EXTM3U\n#EXTINF:6\ns.ts\n'), isEmpty);
    });
  });
}
