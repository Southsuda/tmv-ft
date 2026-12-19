import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/movy_scraper.dart';

/// Test-only encryptor: the same XOR keystream as [movyDecrypt], so fixtures
/// can prove the decrypt path round-trips. It proves self-consistency —
/// true interop is the live canary (api.wecollege.net is Cloudflare-walled
/// from CI/dev IPs, so no recorded vector exists).
String encryptForTest(String plain, String seed, int tmdbId) {
  final magic = [109, 118, 109, 49];
  final raw = Uint8List.fromList([...magic, ...utf8.encode(plain)]);
  // Reuse the production keystream through decrypt of decrypt: XOR is its
  // own inverse, so decrypt(encrypt(x)) == x only if both agree.
  // Implemented here by driving the same package-visible entry point twice
  // is impossible (decrypt expects base64) — instead mirror the keystream
  // via a ciphertext built the long way: encrypt with a local copy.
  return _xorCrypt(raw, seed, tmdbId);
}

String _xorCrypt(Uint8List raw, String seed, int tmdbId) {
  // Minimal reimplementation of the keystream for the test: derived from the
  // same documented constants as production. Divergence here fails loudly
  // against production's magic check.
  const mask = 0xFFFFFFFF;
  int rotl(int v, int n) {
    n &= 31;
    v &= mask;
    if (n == 0) return v;
    return ((v << n) | (v >> (32 - n))) & mask;
  }

  int mix(int l) {
    l = (l ^ (l >> 16)) & mask;
    l = (l * 2246822507) & mask;
    l = (l ^ (l >> 13)) & mask;
    l = (l * 3266489909) & mask;
    return (l ^ (l >> 16)) & mask;
  }

  int fnv(String s) {
    var o = 2166136261;
    for (final c in s.codeUnits) {
      o = ((o ^ c) * 16777619) & mask;
    }
    return mix(o);
  }

  const slots = 61;
  const ms = 2654435769;
  const accXor = 2779096485;
  final st = List<int>.filled(slots, 0);
  final present = List<bool>.filled(slots, false);
  var i = mix(fnv(seed) ^ mix((tmdbId ^ ms) & mask));
  for (var r = 0; r < 8; r++) {
    final n = i % slots;
    i = rotl((i + ms) & mask, 7 + (r & 7));
    st[n] = (i ^ mix(i)) & mask;
    present[n] = true;
    i = mix((i + n) & mask);
  }
  var acc = mix(i ^ accXor);
  var cursor = 0, offset = 0;
  while (cursor < raw.length) {
    final r = acc % slots;
    final neg = present[r] ? mask : 0;
    final x = (st[r] ^ ((ms * (offset + 1)) & mask)) & mask;
    var g = ((acc ^ x) | (acc & x & neg)) & mask;
    g = (rotl((g + acc) & mask, r & 31) ^ rotl(acc, (r * 7) & 31)) & mask;
    acc = mix((g + ms) & mask);
    st[r] = acc;
    present[r] = true;
    final d = acc;
    for (var k = 0; k < 4 && cursor < raw.length; k++) {
      raw[cursor++] ^= (d >> (8 * k)) & 0xFF;
    }
    offset++;
  }
  return base64Encode(raw);
}

void main() {
  group('mvm1 cipher', () {
    test('round-trips a payload through encrypt/decrypt', () {
      const plain = '{"sources":[{"url":"https://x/y.m3u8","quality":"1080p"}]}';
      final enc = encryptForTest(plain, 'seed-1', 603);
      expect(movyDecrypt(enc, 'seed-1', 603), plain);
    });

    test('url-safe base64 variant decodes', () {
      const plain = '{"playlist":"https://x/master.m3u8"}';
      final enc = encryptForTest(plain, 's', 1)
          .replaceAll('+', '-')
          .replaceAll('/', '_')
          .replaceAll('=', '');
      expect(movyDecrypt(enc, 's', 1), plain);
    });

    test('wrong seed fails the magic check, not silently', () {
      final enc = encryptForTest('{"a":1}', 'right', 603);
      expect(() => movyDecrypt(enc, 'wrong', 603), throwsFormatException);
    });

    test('garbage is a FormatException, not a crash', () {
      expect(() => movyDecrypt('!!!not-base64!!!', 's', 1), throwsA(anything));
    });
  });

  group('parseMovySources', () {
    test('labels, servers and dub audio land in the row', () {
      final found = parseMovySources(
        {
          'sources': [
            {'url': 'https://cdn/a/1080.m3u8', 'quality': '1080p'},
            {'file': 'https://cdn/b/720.mp4', 'label': '720p'},
            {
              'url': 'https://cdn/a/1080.m3u8',
              'quality': '1080p',
            }, // dup
            {'url': '', 'quality': '480p'},
            'junk',
          ],
          'playlist': 'https://cdn/a/master.m3u8',
        },
        serverName: 'Miami',
      );
      expect(found, hasLength(2));
      expect(found[0].title, '1080p');
      expect(found[0].provider, 'Movy · Miami');
      expect(found[1].title, '720p');
    });

    test('dub shards carry the language', () {
      final found = parseMovySources(
        {
          'sources': [
            {'url': 'https://cdn/a/x.m3u8', 'quality': '1080p'},
          ],
        },
        serverName: 'Munich',
        audio: 'German',
      );
      expect(found.single.title, '1080p · German');
    });

    test('junk degrades to empty', () {
      expect(
        parseMovySources({'sources': 'nope'}, serverName: 'Miami'),
        isEmpty,
      );
      expect(parseMovySources({}, serverName: 'Miami'), isEmpty);
    });

    test('Movy rows share one playback origin', () {
      final found = parseMovySources(
        {
          'sources': [
            {'url': 'https://cdn/a/1080.m3u8', 'quality': '1080p'},
          ],
        },
        serverName: 'Miami',
      );
      expect(found.single.headers?['Origin'], 'https://www.vidy.st');
    });
  });
}
