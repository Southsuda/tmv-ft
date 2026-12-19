/// RB Live stream URLs arrive ROT47-encoded with an 8-character prefix.
///
/// `com.rblive.common.utils.RBCrypto.decodeStreamUrl`:
///   `rot47(s).substring(8)`
///
/// Verified against two live responses — see `test/rblive_crypto_test.dart`.
library;

/// ROT47 over the printable ASCII range (`!`..`~`, 94 characters).
///
/// Characters outside that range pass through untouched, so a malformed or
/// non-ASCII payload degrades instead of throwing.
String rot47(String input) {
  final units = input.codeUnits;
  final out = List<int>.filled(units.length, 0);
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    out[i] = (c >= 33 && c < 127) ? ((c - 33 + 47) % 94) + 33 : c;
  }
  return String.fromCharCodes(out);
}

/// Decode a ciphered `stream.url` field into a playable URL.
///
/// Returns an empty string when the payload is too short to carry a URL
/// (the first 8 characters are a prefix, not part of the address).
String decodeStreamUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length <= 8) return '';
  return rot47(trimmed).substring(8);
}
