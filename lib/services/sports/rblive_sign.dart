/// RB Live play-URL signing — the piece that made `/super/` feeds unplayable.
///
/// Recovered from `com.rblive.common.utils.UrlTools` (RBTV+ 3.0.323):
///
/// ```java
/// String host  = Uri.parse(playUrl).getHost();
/// String token = "/token-" + encodeStreamTokenA(rbSession) + "/";
/// return playUrl.replace("https://" + host + "/", "https://" + host + token);
///
/// encodeStreamTokenA(s) = Uri.encode(Base64(AES/CTR/NoPadding(key, iv, s))) + "a"
///   key = "a7981cc9eb2f4d19dcfea57b101ecd89"   (32 ASCII bytes → AES-256)
///   iv  = "8017d3a8f1400d2f"                  (16 ASCII bytes)
/// ```
///
/// `rbSession` is the **`rb-session` response header** of `GET /api/stream/detail`
/// (`MatchRepository.getStreamDetail`, `Constants.HEADERS.KEY_RB_SESSION`).
///
/// Decrypting a token captured from the app's own stream cache shows what it
/// carries: `<uuid>-<client-public-ip>-<epoch-seconds>asid<accountId>`, e.g.
/// `93ad4dae-b8a3-482b-b4bd-4c964f983e35-103.3.220.90-1792896941asid139994`.
/// That is why a token minted on one device cannot be replayed from another
/// (different IP) and why it dies within minutes — it must be minted on the
/// phone, immediately before playback. Doing exactly that is what this file is
/// for.
///
/// Consequence for the player: the signed URL is `https://<same host>/token-…/
/// <original path>`, and **the original URL must be https** — the upstream code
/// is a literal string replace of `https://<host>/`, so an `http://` feed URL
/// is silently left unsigned (that is why every hand-built URL 403'd).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:pointycastle/export.dart' show AESEngine, CTRStreamCipher, KeyParameter, ParametersWithIV;

const String _kTokenKey = 'a7981cc9eb2f4d19dcfea57b101ecd89';
const String _kTokenIv = '8017d3a8f1400d2f';

/// AES-256-CTR over [rbSession], Base64 (no wrap), URI-escaped, with the
/// upstream's trailing `a` marker.
String encodeStreamTokenA(String rbSession) {
  final key = Uint8List.fromList(utf8.encode(_kTokenKey));
  final iv = Uint8List.fromList(utf8.encode(_kTokenIv));
  final cipher = CTRStreamCipher(AESEngine())
    ..init(true, ParametersWithIV(KeyParameter(key), iv));
  final input = Uint8List.fromList(utf8.encode(rbSession));
  final out = Uint8List(input.length);
  cipher.processBytes(input, 0, input.length, out, 0);
  // android.util.Base64.NO_WRAP == plain Base64 with no '\n'.
  // android.net.Uri.encode escapes everything outside A-Za-z0-9-_.!~*'().
  return '${Uri.encodeComponent(base64.encode(out))}a';
}

/// `https://<host>/<path>` → `https://<host>/token-<…>a/<path>`.
///
/// Returns [playUrl] unchanged when [rbSession] is empty, or when the URL has no
/// host (nothing sensible to sign).
String signPlayUrl(String playUrl, String rbSession) {
  if (rbSession.isEmpty) return playUrl;
  final uri = Uri.tryParse(playUrl);
  if (uri == null || uri.host.isEmpty) return playUrl;
  final path = uri.path.startsWith('/') ? uri.path.substring(1) : uri.path;
  final query = uri.hasQuery ? '?${uri.query}' : '';
  return 'https://${uri.host}/token-${encodeStreamTokenA(rbSession)}/$path$query';
}

/// Debug helper: decrypt a token back to the session string it carries.
///
/// AES-CTR is symmetric and the key/iv are the upstream constants, so this
/// turns any captured token into `<uuid>-<ip>-<epoch>asid<id>` — useful to prove
/// where a token came from, and to see whose IP/time it is bound to.
String decodeStreamToken(String token) {
  var s = token.endsWith('a') ? token.substring(0, token.length - 1) : token;
  s = Uri.decodeComponent(s);
  final raw = base64.decode(s);
  final cipher = CTRStreamCipher(AESEngine())
    ..init(false, ParametersWithIV(
        KeyParameter(Uint8List.fromList(utf8.encode(_kTokenKey))),
        Uint8List.fromList(utf8.encode(_kTokenIv))));
  final out = Uint8List(raw.length);
  cipher.processBytes(Uint8List.fromList(raw), 0, raw.length, out, 0);
  return utf8.decode(out, allowMalformed: true);
}
