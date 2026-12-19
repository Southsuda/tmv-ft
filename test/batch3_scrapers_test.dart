import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:tmovies_flutter/data/scrapers/cinemaarmy_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/fsonline_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/lookmovie_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/meowtv_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidlux_scraper.dart';
import 'package:tmovies_flutter/data/scrapers/vidly_scraper.dart';

Uint8List vidluxEncryptForTest(String plain) {
  final key =
      Uint8List.fromList(sha256.convert(utf8.encode(_vidluxPassphrase)).bytes);
  final iv = Uint8List.fromList(List.generate(12, (i) => i));
  final gcm = GCMBlockCipher(AESEngine())
    ..init(true, AEADParameters(KeyParameter(key), 128, iv, Uint8List(0)));
  final cipher = gcm.process(Uint8List.fromList(utf8.encode(plain)));
  return Uint8List.fromList([...iv, ...cipher]);
}

const _vidluxPassphrase = 'vidlux-stream-encryption-2026-secure-key';

void main() {
  group('extractVidluxToken', () {
    test('finds the dotted token', () {
      expect(
        extractVidluxToken('x 1234567890123.abcdef12.0123456789abcdef'
            '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef y'),
        startsWith('1234567890123.'),
      );
    });

    test('finds requestToken and empty when absent', () {
      expect(
          extractVidluxToken('var requestToken: "abc_def-1.2"'), 'abc_def-1.2');
      expect(extractVidluxToken('<html>nope</html>'), isEmpty);
    });
  });

  group('vidluxDecrypt', () {
    test('round-trips a GCM envelope', () {
      final enc = base64Encode(vidluxEncryptForTest('{"streams":[]}'));
      expect(
        vidluxDecrypt({'encrypted': true, 'data': enc}),
        {'streams': []},
      );
    });

    test('plain answers pass through, missing data passes through too', () {
      expect(vidluxDecrypt({'streams': []}), {'streams': []});
      // Encrypted flag without data cannot decrypt — returned as-is, like the
      // reference, so the caller treats it as "no streams", not a crash.
      expect(vidluxDecrypt({'encrypted': true}), {'encrypted': true});
      expect(vidluxDecrypt(null), isNull);
    });
  });

  group('parseVidluxAnswer', () {
    test('streams become rows, relative urls resolve', () {
      final found = parseVidluxAnswer(
        '{"streams":[{"file":"/s/x.m3u8","quality":"1080"},'
        '{"url":"https://x/y.mp4","quality":"HD"}]}',
        server: 'Robot',
      );
      expect(found.map((s) => s.url),
          ['https://vidlux.xyz/s/x.m3u8', 'https://x/y.mp4']);
      expect(found.first.title, '1080p');
      expect(found.first.provider, 'VidLux · Robot');
    });
  });

  group('vidly helpers', () {
    test('sealed blob regex needs the v1 prefix and length', () {
      expect(extractVidlySealed('v1.${'a' * 100}'), isNotNull);
      expect(extractVidlySealed('v1.short'), isNull);
      expect(extractVidlySealed('nope'), isNull);
    });

    test('non-blobs and junk do not decrypt', () {
      expect(vidlyDecrypt('v1.short'), isNull);
      expect(vidlyDecrypt('nope'), isNull);
    });

    test('junk urls are junk', () {
      expect(isVidlyJunkUrl('https://x/tiles/1.jpg'), isTrue);
      expect(isVidlyJunkUrl('https://x/thumb.jpg'), isTrue);
      expect(isVidlyJunkUrl(''), isTrue);
      expect(isVidlyJunkUrl('https://x/master.m3u8'), isFalse);
    });
  });

  group('parseMeowtvResult', () {
    test('all four shapes become streams', () {
      expect(
        parseMeowtvResult('https://x/a.mp4').single.url,
        'https://x/a.mp4',
      );
      expect(
        parseMeowtvResult({'url': 'https://x/b.m3u8', 'quality': 'HD'})
            .single
            .quality,
        'HD',
      );
      expect(
        parseMeowtvResult({
          'sources': [
            {'url': 'https://x/c.mp4', 'quality': '720p'},
          ],
        }).single.url,
        'https://x/c.mp4',
      );
      expect(
        parseMeowtvResult({
          'stream': {'url': 'https://x/d.mp4', 'quality': '480p'},
        }).single.quality,
        '480p',
      );
    });

    test('junk is empty', () {
      expect(parseMeowtvResult(null), isEmpty);
      expect(parseMeowtvResult({'nope': 1}), isEmpty);
    });
  });

  group('cinemaarmy', () {
    test('token is a 64-hex HMAC of id:minute', () {
      final token = buildCinemaToken('603', 123456);
      expect(token, matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(buildCinemaToken('603', 123457), isNot(token));
    });

    test('plain urls pass through, junk is empty', () {
      expect(cinemaDecryptUrl('https://x/a.m3u8'), 'https://x/a.m3u8');
      expect(cinemaDecryptUrl('not base64!!!'), isEmpty);
    });
  });

  group('lookmovie helpers', () {
    test('match prefers year, then title, then first', () {
      const results = [
        {'slug': 'a', 'year': '1998', 'title': 'The Matrix'},
        {'slug': 'b', 'year': '1999', 'title': 'The Matrix'},
      ];
      expect(
          pickLookmovieMatch(results, title: 'The Matrix', year: '1999')?['slug'],
          'b');
      expect(
          pickLookmovieMatch(results, title: 'zzz', year: '')?['slug'], 'a');
    });

    test('storage blob yields hash and expires', () {
      final storage = extractLookmovieStorage(
          'window["movie_storage"] = {hash: "abc", expires: 123};');
      expect(storage?.hash, 'abc');
      expect(storage?.expires, '123');
      expect(extractLookmovieStorage('nope'), isNull);
    });

    test('streams map becomes one row per m3u8', () {
      final found = parseLookmovieStreams(
        {'1080p': 'https://x/a.m3u8', 'trailer': 'https://x/t.mp4'},
        origin: 'https://www.lookmovie2.to',
      );
      expect(found.single.url, 'https://x/a.m3u8');
      expect(found.single.provider, 'LookMovie · 1080p');
    });
  });

  group('fsonline helpers', () {
    test('search link, movie id, embeds and file regexes', () {
      expect(
        extractFsonlineLink(
          '<a href="https://www3.fsonline.app/film/the-matrix/">x</a>',
          tv: false,
        )?.slug,
        'the-matrix',
      );
      expect(
        extractFsonlineLink(
          '<a href="https://www3.fsonline.app/seriale/x/">x</a>',
          tv: true,
        )?.url,
        contains('/seriale/'),
      );
      expect(
        extractFsonlineMovieId('<div movie-id="42"></div>'),
        '42',
      );
      final embeds = extractFsonlineEmbeds(
        'data-vs="https://e/x"<span>FileSuN</span>'
        'data-vs="https://e/y"<span>Other</span>',
      );
      expect(embeds.map((e) => e.url), ['https://e/x', 'https://e/y']);
      expect(embeds.first.label, 'filesun');
      expect(
        extractFsonlineFile('var x = {file: "https://e/v.m3u8"}'),
        'https://e/v.m3u8',
      );
      expect(extractFsonlineFile('nothing here'), isNull);
    });
  });
}
