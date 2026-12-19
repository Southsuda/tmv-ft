import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';

void main() {
  group('rot47', () {
    test('is its own inverse', () {
      const input = 'http://play.0xstm2.top/hedy/sx_886663/index.m3u8';
      expect(rot47(rot47(input)), input);
    });

    test('leaves characters outside !..~ alone', () {
      expect(rot47('é\n '), 'é\n ');
    });
  });

  group('decodeStreamUrl', () {
    // RBCrypto.decodeStreamUrl = rot47(s).substring(8).
    //
    // The encoded/decoded table in the source notes is not internally
    // consistent (its cipher decodes to "4http://play.-10xstm2…"), so the rule
    // is pinned with a synthesised vector and the URL those notes claim, and the
    // real captured payloads below are the authority.
    test('rot47 then skip the 8-character prefix', () {
      const raw = "!#u)`abc9EEAi^^A=2J]_IDE>a]E@A^965J^DI0ggeeeb^:?56I]>bFg";
      expect(decodeStreamUrl(raw), "http://play.0xstm2.top/hedy/sx_886663/index.m3u8");
    });

    // Captured live from /api/stream/detail (match 4433208, feed 893121).
    test('decodes a live response', () {
      const raw = "6'5;DbK*9EEAi^^A=2J]`_IDE>a]E@A^965J^DI0ghb`a`^:?56I]>bFg";
      expect(decodeStreamUrl(raw), "http://play.10xstm2.top/hedy/sx_893121/index.m3u8");
    });

    test('returns empty for a payload shorter than the 8-char prefix', () {
      expect(decodeStreamUrl('abc'), '');
      expect(decodeStreamUrl(''), '');
      expect(decodeStreamUrl('12345678'), '');
    });

    test('trims whitespace before decoding', () {
      const raw = "  6'5;DbK*9EEAi^^A=2J]`_IDE>a]E@A^965J^DI0ghb`a`^:?56I]>bFg  ";
      expect(decodeStreamUrl(raw), "http://play.10xstm2.top/hedy/sx_893121/index.m3u8");
    });
  });

  group('fixtures', () {
    test('captured fixtures are present', () {
      for (final name in const [
        'rblive_live_list.bin',
        'rblive_match_detail.bin',
        'rblive_stream_detail.bin',
      ]) {
        final f = File('test/fixtures/$name');
        expect(f.existsSync(), isTrue, reason: '$name missing');
        expect(f.lengthSync(), greaterThan(0));
      }
    });
  });
}
