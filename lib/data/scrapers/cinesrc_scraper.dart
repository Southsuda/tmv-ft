/// CineSrc (`cinesrc.st`) — a Next.js server-action player gated by a two-stage
/// proof-of-work challenge.
///
/// ```text
/// POST https://cinesrc.st/api/c/bootstrap   x-cs-q: base64url([type,id,…])
/// GET  https://cinesrc.st/api/c/issue       cookies x-cs-b/q/r/p → challenge 1
/// POST https://enc-dec.app/api/enc-cinesrc  {type:'seed'}         → seed
///      solve stage 1 in an isolate (custom hash + SHA-256, N leading zero bits)
/// GET  https://cinesrc.st/api/c/stage2/issue → challenge 2
///      solve stage 2 (SHA-256 counter against a reversed target)
/// POST https://enc-dec.app/api/enc-cinesrc  {type:'encrypt'}      → token + actions
/// POST https://cinesrc.st/embed/…           Next-Action: getProviderList
/// POST https://cinesrc.st/embed/…           Next-Action: getStream
/// POST https://enc-dec.app/api/dec-cinesrc  → {url|file|sources[]}
/// ```
///
/// Ported from the VyseTV reference (`cinesrc.js`), including its hash: the
/// challenge is a bespoke mixer over a 2^mB table, run off the UI isolate
/// because it is seconds of hashing.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';

import '../../shared/logger.dart';
import 'cipher_bridge.dart';
import 'stream_scraper.dart';

const _cinesrcApi = 'https://enc-dec.app/api';
const _cinesrcUA =
    'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.37 '
    '(KHTML, like Gecko) Chrome/137.0.0.0 Safari/537.37';
const _embedBase = 'https://cinesrc.st';

int _u32(int x) => x & 0xFFFFFFFF;

int _rotl(int x, int n) {
  final s = n & 31;
  return _u32((x << s) | ((x & 0xFFFFFFFF) >>> (32 - s)));
}

int _imul(int a, int b) {
  final ah = (a >>> 16) & 0xffff;
  final al = a & 0xffff;
  final bh = (b >>> 16) & 0xffff;
  final bl = b & 0xffff;
  return _u32(((ah * bl + al * bh) << 16) + al * bl);
}

const _k = [
  0x46C6C721, 0x4230C311, 0x18223A1D, 0x56389BA7, //
  0xD4A87103, 0x07CB9E2F, 0x73085F9D, 0xD2396A1F, //
  0x23AE5ADD, 0x4646C48F, 0x0F4E0903, 0x808F5F31, //
  0x953D4E07, 0x7E238FFF, 0x634595DF, 0xCB5E4301, //
];

const _schedules = [
  [0, 7, 6, 3, 2, 1, 5, 4, 0, 2, 4, 6, 5, 1, 7, 3],
  [5, 2, 1, 3, 0, 4, 6, 7, 4, 1, 0, 7, 3, 6, 5, 2],
  [4, 0, 2, 1, 5, 7, 6, 3, 2, 6, 0, 7, 4, 3, 5, 1],
  [5, 4, 7, 0, 2, 3, 1, 6, 5, 1, 4, 0, 7, 2, 3, 6],
  [4, 7, 0, 2, 1, 6, 5, 3, 6, 1, 3, 2, 0, 7, 4, 5],
  [0, 7, 2, 6, 3, 4, 5, 1, 6, 5, 0, 2, 7, 1, 4, 3],
  [0, 4, 5, 3, 1, 7, 2, 6, 3, 7, 5, 6, 1, 0, 2, 4],
  [7, 6, 0, 4, 2, 5, 1, 3, 7, 5, 3, 4, 2, 6, 0, 1],
];

const _perms = [
  [3, 5, 1, 0, 2, 4],
  [2, 0, 4, 5, 3, 1],
  [1, 4, 5, 3, 0, 2],
  [2, 0, 1, 5, 4, 3],
  [4, 2, 1, 0, 3, 5],
  [5, 0, 2, 1, 3, 4],
  [4, 5, 1, 0, 3, 2],
  [4, 0, 3, 5, 1, 2],
];

Uint8List _b64dec(String s) {
  var fixed = s.replaceAll('-', '+').replaceAll('_', '/');
  while (fixed.length % 4 != 0) {
    fixed += '=';
  }
  return base64.decode(fixed);
}

String _b64decStr(String s) => utf8.decode(_b64dec(s));

/// Isolate entry point for stage 1 — seconds of hashing off the UI thread.
String solveStage1(Map<String, dynamic> challenge1, String seed) {
  final c = _b64dec(challenge1['w'] as String);
  final view = ByteData.sublistView(c);
  final mode = c[21];
  final diffVal = c[22];
  final varIdx = c[23];
  final rnd = c[24];
  final mB = c[25];
  final sI = c[26];
  final pI = c[27];

  final w0 = view.getUint32(0, Endian.little);
  final w1 = view.getUint32(4, Endian.little);
  final w2 = view.getUint32(8, Endian.little);
  final w3 = view.getUint32(12, Endian.little);
  final w = [w0, w1, w2, w3];

  final size = 1 << mB;
  final s = Uint32List(size);
  var x = _u32(w[varIdx & 3] ^ _k[sI] ^ _imul(_k[8 + sI], varIdx + 1));
  var y = _u32(w[(varIdx + 1) & 3] ^ _k[15 - sI]);

  for (var i = 0; i < size; i++) {
    x = _u32(w[(i + sI) & 3] + x + _imul(_k[(i + varIdx) & 15], i + 1));
    x = _u32(x ^ (x << 13));
    x = _u32(x ^ (x >>> 17));
    x = _u32(x ^ (x << 5));
    y = _rotl(_u32(_imul(_k[(i + 9) & 15], i + 3) ^ y ^ x), i + varIdx + sI);
    s[i] = _u32(_imul(_k[(i + 5) & 15], i ^ varIdx) ^
        _rotl(w[(i + varIdx) & 3], i + sI) ^
        x ^
        y);
  }

  final seedBytes = Uint8List(seed.length ~/ 2);
  for (var i = 0; i < seedBytes.length; i++) {
    seedBytes[i] = int.parse(seed.substring(i * 2, i * 2 + 2), radix: 16);
  }

  final msg = Uint8List(88);
  msg.setRange(24, 24 + 16, c.sublist(0, 16));
  final cfg = mB ^ 0x6B29;
  msg[48] = 4;
  msg[49] = mode;
  msg[50] = varIdx;
  msg[51] = sI;
  msg[52] = pI;
  msg[53] = rnd;
  msg[54] = cfg & 0xff;
  msg[55] = cfg >> 8;
  msg.setRange(56, 56 + seedBytes.length, seedBytes);

  final mask = size - 1;
  final sch = _schedules[sI];
  final perm = _perms[pI];

  for (var n = 0;; n++) {
    final lo = n & 0xFFFFFFFF;
    final hi = n >> 32;

    var ma = _u32(w[0] ^ _k[varIdx] ^ lo);
    var mb = _u32(_rotl(lo, varIdx + 7) ^ w[2]);
    var mc = _u32(w[1] ^ _k[8 + sI] ^ hi);
    var md = _u32(_rotl(lo ^ hi, sI + 11) ^ w[3]);
    var me = _u32(_k[sI + varIdx] ^ lo ^ hi);
    var mf = _u32(_k[15 - varIdx] ^ w[sI & 3]);

    for (var r = 0; r < rnd; r++) {
      final i1 =
          _u32(_rotl(mb, r + 1) ^ _imul(_k[r & 15], mf) ^ me ^ ma) & mask;
      final v1 = s[i1];
      final i2 = _u32(_rotl(me, varIdx + r + 3) ^ _imul(_k[(r + 7) & 15], md) ^
              mc ^
              v1) &
          mask;
      final op = sch[r];

      if (op == 0) {
        ma = _rotl(_u32(ma + md + v1), 5);
        mc = _u32(_imul(mc ^ mf ^ ma, 1187432225) + mb);
      } else if (op == 1) {
        mb = _rotl(mc ^ me ^ mb ^ v1, 11);
        md = _u32(_imul(mb ^ ma, 1110491921) + md);
      } else if (op == 2) {
        mc = _rotl(_u32(mc + mb + v1), 17);
        ma = _u32(_imul(md ^ mf ^ mc, 404896285) ^ ma);
      } else if (op == 3) {
        md = _rotl(ma ^ md ^ v1, 23);
        mb = _u32(_imul(mc ^ me ^ md, 1446550439) + mb);
      } else if (op == 4) {
        ma = _u32(_imul(ma ^ me ^ v1, 0xD4A87103) + _rotl(mb, 7));
        md = _u32(_rotl(_u32(mc + mf + ma), 13) ^ md);
      } else if (op == 5) {
        mc = _u32(_imul(_u32(mc + mf + v1), 130784815) ^ _rotl(md, 9));
        mb = _u32(_rotl(ma ^ me ^ mc, 19) + mb);
      } else if (op == 6) {
        mb = _u32(_imul(mb ^ mf ^ v1, 1929928605) + _rotl(ma, 3));
        mc = _u32(_rotl(_u32(md + me + mb), 15) ^ mc);
      } else {
        md = _u32(_imul(_u32(md + me + v1), 0xD2396A1F) ^ _rotl(mc, 21));
        ma = _u32(_rotl(mb ^ mf ^ md, 27) + ma);
      }

      final v2 = s[i2];
      if (((mf ^ r ^ v1) & 1) == 0) {
        mf = _rotl(_u32(v2 + mf + ma), r + 5);
        me = _u32(_imul(_k[8 + op], v2 ^ me ^ mf) + md);
      } else {
        me = _rotl(v2 ^ me ^ mb, r + 9);
        mf = _u32(_imul(_k[(op + 11) & 15], _u32(v2 + mf + me)) ^ mc);
      }
    }

    final mArr = [ma, mc, mb, md, mf, me];
    final v = [for (final idx in perm) mArr[idx]];

    final msgView = ByteData.sublistView(msg);
    msgView.setUint32(0, v[0], Endian.little);
    msgView.setUint32(4, v[1], Endian.little);
    msgView.setUint32(8, v[2], Endian.little);
    msgView.setUint32(12, v[3], Endian.little);
    msgView.setUint32(16, v[4], Endian.little);
    msgView.setUint32(20, v[5], Endian.little);
    msgView.setUint32(40, lo, Endian.little);
    msgView.setUint32(44, hi, Endian.little);

    final hashBytes = sha256.convert(msg).bytes;
    final b = diffVal ~/ 8;
    final rBits = diffVal % 8;
    var ok = true;
    for (var i = 0; i < b; i++) {
      if (hashBytes[i] != 0) {
        ok = false;
        break;
      }
    }
    if (ok && (rBits == 0 || (hashBytes[b] >> (8 - rBits)) == 0)) {
      return 'm4.${n.toRadixString(16)}';
    }
  }
}

/// Isolate entry point for stage 2.
String solveStage2(Map<String, dynamic> data) {
  final pack = (data['pack'] as List).cast<String>();
  final target = pack[0].split('').reversed.join();
  final salt = pack[3].split('').reversed.join();
  final r = pack[4].split('').reversed.join();

  final body = _b64decStr(r.split('.')[1]);
  final payload = _b64decStr(body.split('.')[1]);
  final difficulty =
      ((json.decode(payload) as Map<String, dynamic>)['d'] as num).toInt();
  final width = (difficulty + 3) ~/ 4;
  final limit = 1 << difficulty;

  for (var counter = 0; counter < limit; counter++) {
    final key = counter.toRadixString(16).padLeft(width, '0');
    final digest = sha256.convert(utf8.encode('$salt$key')).toString();
    if (digest == target) return key;
  }
  throw StateError('no solution found');
}

class CinesrcScraper implements StreamScraper {
  CinesrcScraper({Dio? dio}) : _dio = dio ?? newScraperDio();

  final Dio _dio;

  @override
  String get id => 'cinesrc';

  @override
  String get label => 'CineSrc';

  @override
  bool get needsImdb => false;

  static const _headers = {
    'Origin': _embedBase,
    'Referer': '$_embedBase/',
    'Content-Type': 'text/plain;charset=UTF-8',
    'User-Agent': _cinesrcUA,
  };

  @override
  Future<List<ScrapedSource>> scrape(ScrapeRequest request) async {
    try {
      final isTv = request.isTv;
      final type = isTv ? 'tv' : 'movie';
      final embedUrl = isTv
          ? '$_embedBase/embed/tv/${request.tmdbId}'
              '?s=${request.season ?? 1}&e=${request.episode ?? 1}'
          : '$_embedBase/embed/movie/${request.tmdbId}';

      final fields = [
        type,
        request.tmdbId,
        if (isTv) '${request.season ?? 1}' else null,
        if (isTv) '${request.episode ?? 1}' else null,
      ];
      final encoded =
          base64Url.encode(utf8.encode(json.encode(fields))).replaceAll('=', '');

      final bootstrap = await _fetchJson(
        '$_embedBase/api/c/bootstrap',
        method: 'POST',
        headers: {..._headers, 'x-cs-q': encoded},
        body: '{}',
      );
      if (bootstrap == null) return const [];

      final cookies = {
        'x-cs-b': '20261014-a',
        'x-cs-q': encoded,
        'x-cs-r': '${bootstrap['r']}',
        'x-cs-p': '${bootstrap['p']}',
      };

      final challenge1 = await _fetchJson(
        '$_embedBase/api/c/issue',
        headers: {..._headers, ...cookies},
      );
      if (challenge1 == null) return const [];

      final seedRes = await _fetchJson(
        '$_cinesrcApi/enc-cinesrc',
        method: 'POST',
        headers: const {'Content-Type': 'application/json'},
        body: json.encode({
          'data': {
            'url': embedUrl,
            'user_agent': _cinesrcUA,
            'challenge_data': challenge1,
          },
          'type': 'seed',
        }),
      );
      final seedData = seedRes?['result'];
      if (seedData is! Map) return const [];
      final seed = '${seedData['seed']}';

      final solution1 = await Isolate.run(() => solveStage1(challenge1, seed));

      final challenge2 = await _fetchJson(
        '$_embedBase/api/c/stage2/issue',
        headers: {..._headers, ...cookies},
      );
      if (challenge2 == null) return const [];
      final solution2 = await Isolate.run(() => solveStage2(challenge2));

      final encryptRes = await _fetchJson(
        '$_cinesrcApi/enc-cinesrc',
        method: 'POST',
        headers: const {'Content-Type': 'application/json'},
        body: json.encode({
          'data': {
            'url': embedUrl,
            'user_agent': _cinesrcUA,
            'challenge_data': {
              'stage1': {'challenge': challenge1, 'solution': solution1},
              'stage2': {'challenge': challenge2, 'solution': solution2},
            },
            'state': seedData['state'],
          },
          'type': 'encrypt',
        }),
      );
      final encData = encryptRes?['result'];
      if (encData is! Map) return const [];
      final token = '${encData['token']}::c3::${cookies['x-cs-r']}';
      final nextActions = encData['headers'];
      if (nextActions is! Map) return const [];

      final providersText = await _fetchText(
        embedUrl,
        method: 'POST',
        headers: {
          ..._headers,
          ...cookies,
          'Next-Action': '${nextActions['getProviderList']}',
        },
        body: json.encode(const <dynamic>[]),
      );
      if (providersText == null) return const [];

      List<dynamic>? providers;
      for (final rawLine in providersText.split('\n')) {
        final ci = rawLine.indexOf(':');
        if (ci == -1) continue;
        final candidate = rawLine.substring(ci + 1).trim();
        if (candidate.startsWith('[') && candidate.endsWith(']')) {
          try {
            providers = json.decode(candidate) as List;
            break;
          } catch (_) {}
        }
      }
      if (providers == null || providers.isEmpty) return const [];

      for (final providerObj in providers) {
        if (providerObj is! Map) continue;
        final provider = providerObj['id'];
        final streamPayload = [
          request.tmdbId,
          isTv ? 'show' : type,
          isTv ? '${request.season ?? 1}' : r'$undefined',
          isTv ? '${request.episode ?? 1}' : r'$undefined',
          token,
          provider,
        ];

        final streamRes = await _fetchText(
          embedUrl,
          method: 'POST',
          headers: {
            ..._headers,
            ...cookies,
            'Next-Action': '${nextActions['getStream']}',
          },
          body: json.encode(streamPayload),
        );
        if (streamRes == null) continue;
        if (streamRes.contains('"status":500') ||
            streamRes.contains('invalid_challenge') ||
            streamRes.length < 10) {
          continue;
        }

        final decryptRes = await _fetchJson(
          '$_cinesrcApi/dec-cinesrc',
          method: 'POST',
          headers: const {'Content-Type': 'application/json'},
          body: json.encode({'text': streamRes, 'state': encData['state']}),
        );
        if (decryptRes == null) continue;
        if (_dig(decryptRes, ['status']) != 200) continue;

        var resultData = decryptRes['result'];
        if (resultData is String) {
          try {
            resultData = json.decode(resultData);
          } catch (_) {}
        }

        String? streamUrl;
        Map<String, String>? resultHeaders;
        if (resultData is Map) {
          if (resultData['url'] is List) {
            streamUrl = _dig(resultData, ['url', 0, 'url']) as String?;
          } else if (resultData['url'] is String) {
            streamUrl = resultData['url'] as String;
          } else if (resultData['file'] is String) {
            streamUrl = resultData['file'] as String;
          } else if (resultData['sources'] is List) {
            streamUrl = _dig(resultData, ['sources', 0, 'url']) as String?;
          }
          if (resultData['headers'] is Map) {
            resultHeaders = (resultData['headers'] as Map)
                .map((k, v) => MapEntry('$k', '$v'));
          }
        }
        if (streamUrl == null || streamUrl.isEmpty) continue;
        if (streamUrl.startsWith('/')) streamUrl = '$_embedBase$streamUrl';

        final found = ScrapedSource(
          provider: 'CineSrc',
          title: '${providerObj['name'] ?? provider}',
          url: streamUrl,
          headers: resultHeaders ??
              const <String, String>{
                'Referer': '$_embedBase/',
                'Origin': _embedBase,
              },
        );
        log('scraper cinesrc: 1 stream(s)');
        return [found];
      }
      return const [];
    } catch (e) {
      log('scraper cinesrc: $e');
      return const [];
    }
  }

  Future<Map<String, dynamic>?> _fetchJson(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final text = await _fetchText(
      url,
      method: method,
      headers: headers,
      body: body,
    );
    if (text == null || text.isEmpty) return null;
    try {
      final decoded = json.decode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  Future<String?> _fetchText(
    String url, {
    String method = 'GET',
    Map<String, String> headers = const {},
    String? body,
  }) async {
    final res = await getRaw(
      _dio,
      url,
      headers: headers,
      timeout: const Duration(seconds: 12),
    );
    if (res == null || res.status >= 300) return null;
    return res.body;
  }
}

dynamic _dig(dynamic obj, List<dynamic> path) {
  var cur = obj;
  for (final key in path) {
    if (key is int) {
      if (cur is! List || key >= cur.length) return null;
      cur = cur[key];
    } else {
      if (cur is! Map) return null;
      cur = cur[key];
    }
  }
  return cur;
}
