import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pointycastle/export.dart';
import 'package:tmovies_flutter/data/scrapers/cipher_bridge.dart';

Uint8List _encrypt(Uint8List key, Uint8List iv, String plain) {
  final bytes = utf8.encode(plain);
  final padLen = 16 - (bytes.length % 16);
  final padded = Uint8List.fromList([...bytes, ...List.filled(padLen, padLen)]);
  final cipher = CBCBlockCipher(AESEngine())
    ..init(true, ParametersWithIV(KeyParameter(key), iv));
  final out = Uint8List(padded.length);
  var offset = 0;
  while (offset < padded.length) {
    offset += cipher.processBlock(padded, offset, out, offset);
  }
  return out;
}

void main() {
  group('decodeB64', () {
    test('url-safe alphabet and missing padding decode', () {
      expect(decodeB64('YWI'), [97, 98]);
      expect(decodeB64('YWJj'), utf8.encode('abc'));
    });

    test('garbage throws FormatException', () {
      expect(() => decodeB64('!!!'), throwsFormatException);
    });
  });

  group('aesCbcDecrypt', () {
    final key = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final iv = Uint8List(16);

    test('round-trips a padded block', () {
      final cipher = _encrypt(key, iv, '{"data":{"rows":[]}}');
      final plain = aesCbcDecrypt(key, iv, cipher);
      expect(utf8.decode(plain), '{"data":{"rows":[]}}');
    });

    test('wrong key fails padding, not silent garbage', () {
      final cipher = _encrypt(key, iv, 'hello world, this is long');
      expect(
        () => aesCbcDecrypt(Uint8List(16), iv, cipher),
        throwsFormatException,
      );
    });

    test('unaligned input throws', () {
      expect(() => aesCbcDecrypt(key, iv, Uint8List(10)), throwsFormatException);
      expect(() => aesCbcDecrypt(key, iv, Uint8List(0)), throwsFormatException);
    });
  });

  group('truthy', () {
    test('counts the provider spellings', () {
      expect(truthy(true), isTrue);
      expect(truthy(1), isTrue);
      expect(truthy('yes'), isTrue);
      expect(truthy([1]), isTrue);
      expect(truthy(false), isFalse);
      expect(truthy(0), isFalse);
      expect(truthy(''), isFalse);
      expect(truthy('false'), isFalse);
      expect(truthy('null'), isFalse);
      expect(truthy([]), isFalse);
      expect(truthy(null), isFalse);
    });
  });

  group('audioLabel', () {
    test('tidies the nothing-words to null', () {
      expect(audioLabel('English'), 'English');
      expect(audioLabel('Auto'), isNull);
      expect(audioLabel(''), isNull);
      expect(audioLabel(3), isNull);
    });
  });
}
