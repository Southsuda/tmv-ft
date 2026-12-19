/// Shared HTTP + `enc-dec.app` client for provider scrapers.
///
/// Every scraper in this directory talks to small JSON APIs with the same
/// browser headers. Centralising the Dio setup keeps per-source files to the
/// request shape + parser, and keeps HTML-error handling in one place: Dio
/// responses are always read as `dynamic` and type-checked by the caller, so
/// an error page is a null parse, never a cast throw.
///
/// `enc-dec.app` is the shared token/encrypt service fronting VidUp, VidLink,
/// VidCore, MeowTV, Hexa and CineSrc. Its exact field names are pinned by
/// fixture tests in each scraper's test file.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart';

import '../../shared/logger.dart';

/// Browser-ish client. Timeouts are tight on purpose: the registry fans out
/// across every source, and one slow host must not eat the picker budget.
Dio newScraperDio({Map<String, String>? extraHeaders}) {
  return Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 4),
      receiveTimeout: const Duration(seconds: 6),
      sendTimeout: const Duration(seconds: 4),
      // Never throw on status: a 403/429 page is data for the parser branch,
      // and 429 in particular means "back off this source" (VidLink).
      validateStatus: (_) => true,
      headers: {
        'User-Agent': kScraperUserAgent,
        'Accept': 'application/json, text/plain, */*',
        ...?extraHeaders,
      },
    ),
  );
}

const String kScraperUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 '
    '(KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

/// Status codes that mean "this source is unreachable right now", not
/// "the title has no streams". Callers treat them as an empty result.
bool isDeadHostStatus(int? status) =>
    status == null || status == 403 || status == 429 || status >= 500;

/// GET → decoded JSON-or-null. Never throws for HTTP statuses; only transport
/// errors (timeouts, DNS) propagate, and the registry swallows those per
/// scraper anyway.
Future<dynamic> fetchDynamic(
  Dio dio,
  String url, {
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .get<dynamic>(
          url,
          options: Options(
            headers: headers,
            responseType: ResponseType.json,
            // The caller's budget must reach Dio itself: newScraperDio caps
            // receive at 6 s, so a Future.timeout alone never extends it.
            connectTimeout: timeout,
            receiveTimeout: timeout,
            sendTimeout: timeout,
          ),
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    if (isDeadHostStatus(res.statusCode)) return null;
    return res.data;
  } catch (e) {
    log('cipher_bridge: GET failed $url: $e');
    return null;
  }
}

/// GET → body text or null (for HTML/player pages and SSE streams).
Future<String?> fetchText(
  Dio dio,
  String url, {
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .get<String>(
          url,
          options: Options(
            headers: headers,
            responseType: ResponseType.plain,
            connectTimeout: timeout,
            receiveTimeout: timeout,
            sendTimeout: timeout,
          ),
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    if (isDeadHostStatus(res.statusCode)) return null;
    final body = res.data;
    if (body == null || body.isEmpty) return null;
    return body;
  } catch (e) {
    log('cipher_bridge: text GET failed $url: $e');
    return null;
  }
}

/// POST JSON → decoded JSON-or-null.
Future<dynamic> postJson(
  Dio dio,
  String url, {
  Object? body,
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .post<dynamic>(
          url,
          data: body,
          options: Options(
            headers: {'Content-Type': 'application/json', ...?headers},
            responseType: ResponseType.json,
            connectTimeout: timeout,
            receiveTimeout: timeout,
            sendTimeout: timeout,
          ),
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    if (isDeadHostStatus(res.statusCode)) {
      log('cipher_bridge: POST $url -> ${res.statusCode}');
      return null;
    }
    return res.data;
  } catch (e) {
    log('cipher_bridge: POST failed $url: $e');
    return null;
  }
}

/// Loose truthiness for provider payloads: `1`, `"true"` and non-empty
/// collections count; `0`, `""`, `"false"`, `"null"` and empties do not.
bool truthy(dynamic v) {
  if (v == null || v == false) return false;
  if (v is num) return v != 0;
  if (v is String) {
    final s = v.trim().toLowerCase();
    return s.isNotEmpty &&
        s != '0' &&
        s != 'false' &&
        s != 'no' &&
        s != 'off' &&
        s != 'null' &&
        s != 'undefined';
  }
  if (v is Iterable) return v.isNotEmpty;
  if (v is Map) return v.isNotEmpty;
  return true;
}

/// First truthy string under any of [keys] in a JSON map.
String firstString(Map<dynamic, dynamic> json, List<String> keys) {
  for (final k in keys) {
    final v = json[k];
    if (v is String && v.isNotEmpty) return v;
    if (v is num) return v.toString();
  }
  return '';
}

/// A source's word for a link's language, tidied. Null when it says nothing
/// useful — the row then shows the server instead of "Audio: Auto".
String? audioLabel(dynamic v) {
  if (v is! String) return null;
  final s = v.trim();
  switch (s.toLowerCase()) {
    case '' ||
        'null' ||
        'unknown' ||
        'default' ||
        'auto' ||
        'shared' ||
        'multi':
      return null;
    default:
      return s;
  }
}

/// dig() equivalent: walk [path] through nested maps/lists. Returns null
/// instead of throwing on any shape mismatch.
dynamic dig(dynamic root, List<Object> path) {
  dynamic cur = root;
  for (final key in path) {
    if (key is int) {
      if (cur is List && key >= 0 && key < cur.length) {
        cur = cur[key];
      } else {
        return null;
      }
    } else {
      if (cur is Map && cur.containsKey(key)) {
        cur = cur[key];
      } else {
        return null;
      }
    }
  }
  return cur;
}

/// Title metadata for scrapers that search by title (PurStream, Castle,
/// NetPlayz, 3EyedRaven, LMScript, LookMovie, FSOnline). Uses the same TMDB
/// proxy as Movy — the direct TMDB API needs an app key the scrapers must
/// not carry.
Future<({String title, String year, String runtime})> fetchDbMeta(
  Dio dio,
  int tmdbId,
  bool isTv,
) async {
  try {
    final type = isTv ? 'tv' : 'movie';
    final data = await fetchDynamic(
      dio,
      'https://db.wecollege.net/3/$type/$tmdbId?language=en',
    );
    if (data is! Map) return (title: '', year: '', runtime: '');
    final title = ((isTv ? data['name'] : data['title']) ?? '').toString();
    final date = ((isTv ? data['first_air_date'] : data['release_date']) ?? '')
        .toString();
    final episodes = data['episode_run_time'];
    final runtime =
        '${data['runtime'] ?? (episodes is List && episodes.isNotEmpty ? episodes.first : '')}';
    return (
      title: title,
      year: date.length >= 4 ? date.substring(0, 4) : date,
      runtime: runtime == 'null' || runtime.isEmpty
          ? (isTv ? '24' : '90')
          : runtime,
    );
  } catch (e) {
    log('cipher_bridge: db meta failed: $e');
    return (title: '', year: '', runtime: '');
  }
}

/// POST with a raw string body → status + body text. For multi-stage flows
/// (VidCore family, Castle, NetPlayz, Hexa cap) where the answer is an
/// encrypted blob, not JSON. Never throws for HTTP statuses; only transport
/// errors (timeouts, DNS) yield null.
Future<({int status, String body})?> postText(
  Dio dio,
  String url, {
  Object? body,
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .post<String>(
          url,
          data: body,
          options: Options(headers: headers, responseType: ResponseType.plain),
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    return (status: res.statusCode ?? 0, body: res.data ?? '');
  } catch (e) {
    log('cipher_bridge: POST failed $url: $e');
    return null;
  }
}

/// HEAD → status code, or null on transport errors. For relay probes
/// (StreamOS) where the URL itself is the stream when it answers 2xx.
Future<int?> headStatus(
  Dio dio,
  String url, {
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .head<void>(url, options: Options(headers: headers))
        .timeout(timeout ?? const Duration(seconds: 8));
    return res.statusCode;
  } catch (e) {
    log('cipher_bridge: HEAD failed $url: $e');
    return null;
  }
}

/// URL slug like the providers build it: accents stripped, runs of
/// non-alphanumerics to one dash, no leading/trailing dash.
String slugify(String? text) {
  if (text == null || text.isEmpty) return '';
  var s = text.toLowerCase().split('').map((c) => _accents[c] ?? c).join();
  s = s.replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-|-$'), '');
  return s;
}

const _accents = {
  'à': 'a',
  'á': 'a',
  'â': 'a',
  'ã': 'a',
  'ä': 'a',
  'å': 'a',
  'ç': 'c',
  'è': 'e',
  'é': 'e',
  'ê': 'e',
  'ë': 'e',
  'ì': 'i',
  'í': 'i',
  'î': 'i',
  'ï': 'i',
  'ñ': 'n',
  'ò': 'o',
  'ó': 'o',
  'ô': 'o',
  'õ': 'o',
  'ö': 'o',
  'ù': 'u',
  'ú': 'u',
  'û': 'u',
  'ü': 'u',
  'ý': 'y',
  'ÿ': 'y',
};

/// GET → status + body text, for flows that must distinguish 429/3xx from a
/// playable answer (VidLink stops on 429; VixSrc follows its own embed).
Future<({int status, String body})?> getRaw(
  Dio dio,
  String url, {
  Map<String, String>? headers,
  Duration? timeout,
}) async {
  try {
    final res = await dio
        .get<String>(
          url,
          options: Options(
            headers: headers,
            responseType: ResponseType.plain,
            connectTimeout: timeout,
            receiveTimeout: timeout,
            sendTimeout: timeout,
          ),
        )
        .timeout(timeout ?? const Duration(seconds: 8));
    return (status: res.statusCode ?? 0, body: res.data ?? '');
  } catch (e) {
    log('cipher_bridge: raw GET failed $url: $e');
    return null;
  }
}

/// Base64 that tolerates the URL-safe alphabet and missing padding.
/// Throws [FormatException] on garbage, so callers can tell "bad cipher"
/// from "no streams".
Uint8List decodeB64(String input) {
  var b64 = input.trim().replaceAll('-', '+').replaceAll('_', '/');
  final pad = b64.length % 4;
  if (pad != 0) b64 += '=' * (4 - pad);
  return Uint8List.fromList(base64Decode(b64));
}

/// Async AES-CBC decrypt that yields to the event loop every 512 blocks.
/// The sync version below is fine for small payloads (tests), but a
/// megabyte-scale catalogue answer decrypts for hundreds of ms in pure
/// Dart — called from 43 concurrent scrapers those chunks stack up on the
/// UI isolate and input times out (ANR). Castle/NetPlayz use this one.
Future<Uint8List> aesCbcDecryptAsync(
  Uint8List key,
  Uint8List iv,
  Uint8List ciphertext,
) async {
  if (ciphertext.isEmpty || ciphertext.length % 16 != 0) {
    throw const FormatException('aes: ciphertext is not block-aligned');
  }
  final cipher = CBCBlockCipher(AESEngine())
    ..init(false, ParametersWithIV(KeyParameter(key), iv));
  final out = Uint8List(ciphertext.length);
  var offset = 0;
  var blocks = 0;
  while (offset < ciphertext.length) {
    offset += cipher.processBlock(ciphertext, offset, out, offset);
    if (++blocks % 512 == 0) await Future<void>.delayed(Duration.zero);
  }
  final padLen = out.last;
  if (padLen < 1 || padLen > 16) {
    throw const FormatException('aes: bad padding length');
  }
  for (var i = 0; i < padLen; i++) {
    if (out[out.length - 1 - i] != padLen) {
      throw const FormatException('aes: bad padding bytes');
    }
  }
  return Uint8List.sublistView(out, 0, out.length - padLen);
}

/// AES-CBC decrypt with strict PKCS7 validation. Throws [FormatException]
/// when the key is wrong or the payload is not a cipher answer — never
/// returns half-garbage.
Uint8List aesCbcDecrypt(Uint8List key, Uint8List iv, Uint8List ciphertext) {
  if (ciphertext.isEmpty || ciphertext.length % 16 != 0) {
    throw const FormatException('aes: ciphertext is not block-aligned');
  }
  final cipher = CBCBlockCipher(AESEngine())
    ..init(false, ParametersWithIV(KeyParameter(key), iv));
  final out = Uint8List(ciphertext.length);
  var offset = 0;
  while (offset < ciphertext.length) {
    offset += cipher.processBlock(ciphertext, offset, out, offset);
  }
  final padLen = out.last;
  if (padLen < 1 || padLen > 16) {
    throw const FormatException('aes: bad padding length');
  }
  for (var i = 0; i < padLen; i++) {
    if (out[out.length - 1 - i] != padLen) {
      throw const FormatException('aes: bad padding bytes');
    }
  }
  return Uint8List.sublistView(out, 0, out.length - padLen);
}

/// enc-dec.app stage call: `GET /api/enc-<name>?text=<enc>&stage=<n>`.
/// Returns the decoded body, or null.
Future<Map<String, dynamic>?> encStage(
  Dio dio,
  String apiName,
  String text,
  int stage,
) async {
  final data = await fetchDynamic(
    dio,
    'https://enc-dec.app/api/enc-$apiName'
    '?text=${Uri.encodeComponent(text)}&stage=$stage',
  );
  if (data is Map<String, dynamic>) return data;
  if (data is Map) return data.cast<String, dynamic>();
  return null;
}

/// enc-dec.app decrypt call: `POST /api/dec-<name>` with a JSON body.
/// Returns the decoded body, or null. [timeout] overrides the 8 s default
/// for the rare endpoints that are slow from a phone network (dec-cinejoy
/// routinely exceeds 8 s there while answering in ~300 ms from a desktop).
Future<Map<String, dynamic>?> decCall(
  Dio dio,
  String apiName,
  Map<String, dynamic> body, {
  Duration? timeout,
}) async {
  final data = await postJson(
    dio,
    'https://enc-dec.app/api/dec-$apiName',
    body: body,
    timeout: timeout,
  );
  if (data is Map<String, dynamic>) return data;
  if (data is Map) return data.cast<String, dynamic>();
  return null;
}
