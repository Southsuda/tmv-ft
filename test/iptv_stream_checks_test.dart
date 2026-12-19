/// Stream-sniffing logic and M3U parsing.
///
/// The sniffing predicates are pure, so the interesting cases — an MPEG-TS sync
/// pattern, an HTML error page served with a 200, a dead `.m3u8` that returns a
/// login screen — are testable without a portal. Getting these wrong is
/// expensive: a false positive means the app hands the user a channel that never
/// plays.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/iptv/iptv_network.dart';
import 'package:tmovies_flutter/services/iptv/m3u_parser.dart';

/// A plausible MPEG-TS header: sync byte 0x47 at every 188-byte boundary.
List<int> mpegTs({int packets = 6}) =>
    List<int>.generate(packets * 188, (i) => i % 188 == 0 ? 0x47 : 0x00);

/// An MP4 `ftyp` box header followed by filler.
List<int> mp4() => [0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, ...List<int>.filled(64, 0x21)];

/// What a portal returns for a dead stream: an HTML page, status 200.
List<int> htmlPage() => '<html><body>Subscription expired</body></html>'
    .codeUnits
    .map((c) => c & 0x7f)
    .toList();

void main() {
  group('looksLikeStream — MPEG-TS', () {
    test('accepts a valid transport stream', () {
      expect(IptvAliveChecker.looksLikeStream(mpegTs(), url: 'http://p/live/1.ts'),
          isTrue);
    });

    test('accepts the bare sync byte even in a short buffer', () {
      expect(IptvAliveChecker.looksLikeStream([0x47, 0x00, 0x00], url: 'http://p/1.ts'),
          isTrue);
    });

    test('rejects data that only starts with 0x47', () {
      // One sync byte is noise; three at the right stride is a stream.
      final noise = List<int>.filled(600, 0);
      noise[0] = 0x47;
      expect(IptvAliveChecker.looksLikeStream(noise, url: 'http://p/1.ts'), isFalse);
    });
  });

  group('looksLikeStream — other containers', () {
    test('accepts MP4 via the ftyp box', () {
      expect(IptvAliveChecker.looksLikeStream(mp4(), url: 'http://p/movie/1.mp4'),
          isTrue);
    });

    test('accepts Matroska / WebM', () {
      final mkv = [0x1A, 0x45, 0xDF, 0xA3, ...List<int>.filled(60, 0)];
      expect(IptvAliveChecker.looksLikeStream(mkv, url: 'http://p/1.mkv'), isTrue);
    });

    test('accepts Ogg', () {
      final ogg = [0x4F, 0x67, 0x67, 0x53, ...List<int>.filled(60, 0)];
      expect(IptvAliveChecker.looksLikeStream(ogg, url: 'http://p/1.ogg'), isTrue);
    });
  });

  group('looksLikeStream — HLS', () {
    test('accepts a playlist body', () {
      final m3u8 = '#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:10,\nseg1.ts\n'.codeUnits;
      expect(
          IptvAliveChecker.looksLikeStream(m3u8, url: 'http://p/playlist.m3u8'),
          isTrue);
    });

    test('rejects an .m3u8 URL that serves something else', () {
      // The common real failure: the playlist slot now serves a login page.
      expect(
        IptvAliveChecker.looksLikeStream(htmlPage(), url: 'http://p/playlist.m3u8'),
        isFalse,
      );
    });
  });

  group('looksLikeStream — rejects', () {
    test('an empty buffer', () {
      expect(IptvAliveChecker.looksLikeStream([], url: 'http://p/1.ts'), isFalse);
    });

    test('an HTML error page on a .ts URL', () {
      expect(IptvAliveChecker.looksLikeStream(htmlPage(), url: 'http://p/1.ts'),
          isFalse);
    });

    test('plain text', () {
      expect(
        IptvAliveChecker.looksLikeStream('not a stream'.codeUnits,
            url: 'http://p/1.ts'),
        isFalse,
      );
    });

    test('zero bytes', () {
      expect(IptvAliveChecker.looksLikeStream(List<int>.filled(2048, 0),
              url: 'http://p/1.ts'),
          isFalse);
    });
  });

  group('isDeadContentType', () {
    test('flags the types a portal substitutes for video', () {
      expect(IptvAliveChecker.isDeadContentType('text/html'), isTrue);
      expect(IptvAliveChecker.isDeadContentType('text/html; charset=utf-8'), isTrue);
      expect(IptvAliveChecker.isDeadContentType('application/json'), isTrue);
      expect(IptvAliveChecker.isDeadContentType('text/xml'), isTrue);
      expect(IptvAliveChecker.isDeadContentType('text/plain'), isTrue);
    });

    test('does not flag media types', () {
      expect(IptvAliveChecker.isDeadContentType('video/mp2t'), isFalse);
      expect(IptvAliveChecker.isDeadContentType('application/octet-stream'), isFalse);
      expect(IptvAliveChecker.isDeadContentType('application/vnd.apple.mpegurl'),
          isFalse);
      expect(IptvAliveChecker.isDeadContentType(''), isFalse);
    });
  });

  group('M3uParser', () {
    test('parses a minimal playlist', () {
      final channels = M3uParser.parse('''
#EXTM3U
#EXTINF:-1 tvg-id="news.example" tvg-logo="http://logo.png" group-title="News",BBC News HD
http://p.example/live/news.ts
#EXTINF:-1 group-title="Sports",Sky Sports Main Event
http://p.example/live/sky.ts
''');
      expect(channels, hasLength(2));
      expect(channels[0].name, 'BBC News HD');
      expect(channels[0].group, 'News');
      expect(channels[0].tvgId, 'news.example');
      expect(channels[0].logo, 'http://logo.png');
      expect(channels[0].url, 'http://p.example/live/news.ts');
      expect(channels[1].group, 'Sports');
    });

    test('the name is taken after the last comma', () {
      final channels = M3uParser.parse(
          '#EXTINF:-1 group-title="A, B",Channel, With Comma\nhttp://p/1.ts');
      expect(channels.single.name, 'Channel, With Comma');
    });

    test('a missing duration is tolerated', () {
      final channels =
          M3uParser.parse('#EXTINF:-1,Simple\nhttp://p/1.ts');
      expect(channels.single.name, 'Simple');
    });

    test('an EXTINF with no URL is dropped rather than yielding a blank entry',
        () {
      final channels = M3uParser.parse('''
#EXTM3U
#EXTINF:-1,Dangling entry
#EXTINF:-1,Real entry
http://p/1.ts
''');
      expect(channels, hasLength(1));
      expect(channels.single.name, 'Real entry');
    });

    test('comments and directives other than EXTINF are ignored', () {
      final channels = M3uParser.parse('''
#EXTM3U
#EXTVLCOPT:http-user-agent=Mozilla/5.0
# a plain comment
#EXTINF:-1,Channel
http://p/1.ts
''');
      expect(channels, hasLength(1));
    });

    test('an empty playlist yields nothing', () {
      expect(M3uParser.parse(''), isEmpty);
      expect(M3uParser.parse('#EXTM3U\n'), isEmpty);
    });

    test('windows line endings parse the same as unix', () {
      final channels = M3uParser.parse(
          '#EXTM3U\r\n#EXTINF:-1,Channel\r\nhttp://p/1.ts\r\n');
      expect(channels.single.name, 'Channel');
    });

    test('groupByCategory buckets and labels the uncategorised', () {
      final channels = M3uParser.parse('''
#EXTM3U
#EXTINF:-1 group-title="News",A
http://p/a.ts
#EXTINF:-1 group-title="News",B
http://p/b.ts
#EXTINF:-1,C
http://p/c.ts
''');
      final groups = M3uParser.groupByCategory(channels);
      expect(groups['News'], hasLength(2));
      expect(groups['Uncategorised'], hasLength(1));
    });

    test('isHls flags m3u8 urls', () {
      final channels = M3uParser.parse(
          '#EXTM3U\n#EXTINF:-1,H\nhttp://p/h.m3u8\n#EXTINF:-1,T\nhttp://p/t.ts');
      expect(channels[0].isHls, isTrue);
      expect(channels[1].isHls, isFalse);
    });
  });

  group('IptvVerifier configuration', () {
    test('defaults to checking playback for discovered portals', () {
      final v = IptvVerifier();
      expect(v.checkPlayback, isTrue);
    });

    test('can disable playback check when explicitly requested', () {
      final v = IptvVerifier(checkPlayback: false);
      expect(v.checkPlayback, isFalse);
    });
  });
}