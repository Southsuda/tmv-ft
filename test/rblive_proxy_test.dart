import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_proxy.dart';

const String live = '''
#EXTM3U
#EXT-X-VERSION:3
#EXT-X-TARGETDURATION:3
#EXT-X-MEDIA-SEQUENCE:1258
#EXTINF:3,
sg-tsv7.3xstm2.one_3x_896423-1792911653885.json?_ver=1792911660&_s1=869780e5
#EXTINF:3,
sg-tsv7.3xstm2.one_3x_896423-1792911657749.json?_ver=1792911660&_s1=c392d1da
#EXT-X-ENDLIST
''';

void main() {
  test('rewriteLivePlaylist keeps tags and maps every URI', () {
    var n = 0;
    final out = rewriteLivePlaylist(live, (_) => '/live/${++n}');
    expect(out, contains('#EXT-X-VERSION:3'));
    expect(out, contains('#EXT-X-MEDIA-SEQUENCE:1258'));
    expect(out, contains('#EXT-X-TARGETDURATION:3'));
    expect(out, contains('#EXTINF:3,'));
    expect(out, contains('/live/1'));
    expect(out, contains('/live/2'));
    expect(out, isNot(contains('sg-tsv7.3xstm2.one')));
    expect(n, 2);
  });

  test('rewriteLivePlaylist rewrites URI="…" inside key/map tags', () {
    const body = '#EXTM3U\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="k.key"\n'
        '#EXT-X-MAP:URI="init.mp4"\n'
        'seg1.m4s\n';
    final out = rewriteLivePlaylist(body, (u) => 'LOCAL($u)');
    expect(out, contains('URI="LOCAL(k.key)"'));
    expect(out, contains('URI="LOCAL(init.mp4)"'));
    expect(out, contains('LOCAL(seg1.m4s)'));
  });

  test('ffmpeg-style blank lines and comments survive', () {
    final out = rewriteLivePlaylist('\n#EXTM3U\n\n# comment\nseg.ts\n', (u) => 'X');
    expect(out.trim(), '#EXTM3U\n# comment\nX');
  });
}
