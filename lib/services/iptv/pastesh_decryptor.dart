/// paste.sh decryption, ported from the browser tool's `pasteSh.js`.
///
/// paste.sh posts arrive as `https://paste.sh/<id>#<clientKey>`. The body at
/// `<id>.txt` is:
///
/// ```text
/// <serverKey>
/// <base64 ciphertext>
/// ```
///
/// and the ciphertext layout is `[8-byte magic][8-byte salt][AES-CBC payload]`.
/// The passphrase is `id + serverKey + clientKey + 'https://paste.sh'`, run
/// through PBKDF2-HMAC-SHA512 with **one** iteration to produce 48 bytes
/// (32 key + 16 IV). Older pastes used OpenSSL's EVP_BytesToKey (MD5) instead,
/// so that path is kept as a fallback.
///
/// One iteration is not a security weakness to fix here — it is what the service
/// does, and reproducing it exactly is the whole point. Changing it yields
/// garbage rather than plaintext.
///
/// Pure Dart (`pointycastle`, `crypto`), so this adds nothing to the APK's
/// native surface.
library;

import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/foundation.dart';
import 'package:pointycastle/export.dart';

class PasteShDecryptor {
  const PasteShDecryptor._();

  /// Fetch is injected so the crypto can be tested without a network.
  static Future<String> decrypt(
    String urlWithHash,
    Future<String> Function(String url) fetchText,
  ) async {
    final hashIndex = urlWithHash.indexOf('#');
    if (hashIndex <= 0) {
      throw const FormatException('paste.sh url needs a #clientKey fragment');
    }
    final baseUrl = urlWithHash.substring(0, hashIndex);
    final clientKey = urlWithHash.substring(hashIndex + 1);
    final id = baseUrl.substring(baseUrl.lastIndexOf('/') + 1);
    if (id.isEmpty) throw const FormatException('paste.sh url has no id');

    var raw = await fetchText(baseUrl);
    if (raw.isEmpty || raw.contains('404 Not Found')) {
      raw = await fetchText('$baseUrl.txt');
    }

    String serverKey = '';
    String b64 = '';

    if (raw.contains('<form') || raw.contains('name="content"') || raw.contains('name=content')) {
      final mContent = RegExp(r'name="?content"?\s+value="([^"]+)"').firstMatch(raw);
      final mServerKey = RegExp(r'name="?serverkey"?\s*value="([^"]*)"').firstMatch(raw);
      if (mContent != null) {
        b64 = mContent.group(1)!;
        serverKey = mServerKey?.group(1) ?? '';
      }
    }

    if (b64.isEmpty) {
      final lines = const LineSplitter().convert(raw);
      serverKey = (lines.isEmpty ? '' : lines.first).trim();
      b64 = lines.skip(1).join().trim();
    }

    if (b64.isEmpty) throw const FormatException('paste.sh: no ciphertext');

    final cipherBytes = _b64ToBytes(b64);
    if (cipherBytes.length < 17) {
      throw const FormatException('paste.sh: ciphertext too short');
    }
    final salt = cipherBytes.sublist(8, 16);
    final ciphertext = cipherBytes.sublist(16);

    final passphrase = utf8.encode('$id$serverKey$clientKey' 'https://paste.sh');

    // Preferred path: PBKDF2-HMAC-SHA512, 1 iteration, 48 bytes out.
    try {
      final derived = _pbkdf2Sha512(passphrase, salt, 1, 48);
      return _aesCbcDecrypt(
        ciphertext,
        derived.sublist(0, 32),
        derived.sublist(32, 48),
      );
    } catch (_) {
      // Fall through to the legacy derivation.
    }

    final kv = _evpBytesToKey(passphrase, salt, 32, 16);
    return _aesCbcDecrypt(ciphertext, kv.$1, kv.$2);
  }

  static Uint8List _b64ToBytes(String b64) {
    final clean = b64.replaceAll(RegExp(r'\s+'), '');
    // Normalise URL-safe base64, then let base64Decode handle padding.
    final normalised = clean.replaceAll('-', '+').replaceAll('_', '/');
    final padded =
        normalised + ('=' * ((4 - normalised.length % 4) % 4));
    return base64Decode(padded);
  }

  /// PBKDF2-HMAC-SHA512, one iteration, [length] bytes out.
  ///
  /// `deriveKey` writes into a caller-supplied buffer and returns how many
  /// bytes it produced; that is the shape `KeyDerivator` exposes, so the buffer
  /// is allocated here rather than by the caller.
  static Uint8List _pbkdf2Sha512(
      List<int> password, Uint8List salt, int iterations, int length) {
    final derivator = PBKDF2KeyDerivator(HMac(SHA512Digest(), 128));
    derivator.init(Pbkdf2Parameters(salt, iterations, length));
    return derivator.process(Uint8List.fromList(password));
  }

  /// OpenSSL's `EVP_BytesToKey` with MD5 and no salt rounds beyond the first.
  static (Uint8List, Uint8List) _evpBytesToKey(
      List<int> password, Uint8List salt, int keyLen, int ivLen) {
    final needed = keyLen + ivLen;
    final chunks = <Uint8List>[];
    var previous = Uint8List(0);
    var total = 0;
    while (total < needed) {
      final input = Uint8List(previous.length + password.length + salt.length)
        ..setRange(0, previous.length, previous)
        ..setRange(previous.length, previous.length + password.length, password)
        ..setRange(previous.length + password.length,
            previous.length + password.length + salt.length, salt);
      previous = Uint8List.fromList(crypto.md5.convert(input).bytes);
      chunks.add(previous);
      total += previous.length;
    }
    final all = Uint8List(total);
    var offset = 0;
    for (final c in chunks) {
      all.setRange(offset, offset + c.length, c);
      offset += c.length;
    }
    return (
      Uint8List.sublistView(all, 0, keyLen),
      Uint8List.sublistView(all, keyLen, keyLen + ivLen),
    );
  }

  static String _aesCbcDecrypt(
      Uint8List ciphertext, Uint8List key, Uint8List iv) {
    final cipher = CBCBlockCipher(AESEngine())
      ..init(false, ParametersWithIV(KeyParameter(key), iv));

    final padded = Uint8List(ciphertext.length);
    var offset = 0;
    while (offset < ciphertext.length) {
      offset += cipher.processBlock(ciphertext, offset, padded, offset);
    }

    final padLen = padded.last;
    if (padLen > 0 && padLen <= 16) {
      return utf8.decode(padded.sublist(0, padded.length - padLen),
          allowMalformed: true);
    }
    return utf8.decode(padded, allowMalformed: true);
  }

  /// Exposed for tests: the two derivations, so the shapes can be pinned
  /// without needing a live paste.
  @visibleForTesting
  static Uint8List derivePrimaryForTest(List<int> password, Uint8List salt) =>
      _pbkdf2Sha512(password, salt, 1, 48);

  @visibleForTesting
  static (Uint8List, Uint8List) deriveLegacyForTest(
          List<int> password, Uint8List salt) =>
      _evpBytesToKey(password, salt, 32, 16);
}