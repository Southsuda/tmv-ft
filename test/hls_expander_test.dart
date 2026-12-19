import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/hls_expander.dart';

const _master = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-STREAM-INF:BANDWIDTH=5280000,RESOLUTION=1920x1080,CODECS="avc1.640028,mp4a.40.2"
1080p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=2100000,RESOLUTION=1280x720
720p/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=860000
audio-only/index.m3u8
''';

void main() {
  test('splits a master into renditions with labels', () {
    final variants =
        parseHlsMaster(_master, Uri.parse('https://cdn.test/v/master.m3u8'));

    expect(variants, hasLength(3));
    expect(variants[0].height, 1080);
    expect(variants[0].bandwidth, 5280000);
    expect(variants[0].label, '1080p · 5.3 Mbps');
    // Relative URIs resolve against the master's own path.
    expect(variants[0].url, 'https://cdn.test/v/1080p/index.m3u8');
    expect(variants[2].height, isNull);
    expect(variants[2].label, '0.9 Mbps');
  });

  test('a media playlist yields nothing', () {
    const media = '#EXTM3U\n#EXTINF:6.0,\nseg1.ts\n#EXT-X-ENDLIST';
    expect(parseHlsMaster(media, Uri.parse('https://cdn.test/v/1080p.m3u8')),
        isEmpty);
  });

  test('junk yields nothing', () {
    expect(parseHlsMaster('', Uri.parse('https://cdn.test/')), isEmpty);
    expect(parseHlsMaster('<html>nope</html>', Uri.parse('https://cdn.test/')),
        isEmpty);
    expect(
        parseHlsMaster('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\n',
            Uri.parse('https://cdn.test/')),
        isEmpty);
  });
}
