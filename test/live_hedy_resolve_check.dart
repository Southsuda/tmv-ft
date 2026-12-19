// Manual: `flutter test test/live_hedy_resolve_check.dart -r expanded`
// Reproduces HedyRelay._resolveSigned for the two hedy feeds of a live match,
// showing exactly which step fails (the server swallows every error there).
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart'
    show DioRbFetcher;

// Same helpers the server uses (copied from tool/rb_api_server_pure.dart).
String rot47(String s) {
  final out = StringBuffer();
  for (final code in s.codeUnits) {
    if (code >= 33 && code <= 126) {
      out.writeCharCode(33 + ((code - 33 + 47) % 94));
    } else {
      out.writeCharCode(code);
    }
  }
  return out.toString();
}

String decodeStreamUrl(String raw) {
  final t = raw.trim();
  if (t.length <= 8) return '';
  return rot47(t).substring(8);
}

String? findStreamUrl(Uint8List buf) {
  final printable = <String>[];
  var cur = '';
  for (final b in buf) {
    if (b >= 32 && b < 127) {
      cur += String.fromCharCode(b);
    } else {
      if (cur.length > 8) printable.add(cur);
      cur = '';
    }
  }
  if (cur.length > 8) printable.add(cur);
  final re = RegExp('^https?://\\S+?\\.m3u8', caseSensitive: false);
  for (final p in printable) {
    for (var i = 0; i < p.length; i++) {
      // Mirrors the fixed server code: guard `substring(8)` (was RangeError).
      final rot = rot47(p.substring(i));
      if (rot.length < 8) break;
      final sliced = rot.substring(8);
      if (!sliced.startsWith('http')) continue;
      final m = re.firstMatch(sliced);
      if (m != null) return m.group(0);
    }
  }
  return null;
}

void main() {
  const matchId = 4515514;
  const sportType = 1;
  const hosts = [
    'https://apis-data10.tcpwe138stya.ru',
    'https://apis-data10.tcllu137fien.ru',
  ];
  const ua =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36';

  test('resolve both hedy feeds the way the server does', () async {
    final fetch = DioRbFetcher().call;
    for (final sid in [1016868, 1014669]) {
      print('\n=== streamId $sid ===');
      for (final api in hosts) {
        final url = '$api/api/stream/detail?streamId=$sid&siteType=2001'
            '&continent=AS&country=ID&digit=seth'
            '&matchId=$matchId&sportType=$sportType';
        final res = await fetch(url, headers: {
          'user-agent': ua,
          'origin': 'https://www.fctv33go.quest',
          'referer': 'https://www.fctv33go.quest/',
        });
        print('  $api -> http ${res.status}, ${res.body.length} bytes');
        if (!res.ok) continue;
        String? found;
        try {
          found = findStreamUrl(res.body);
        } catch (e) {
          found = 'THROWS: $e';
        }
        print('  findStreamUrl      -> ${found ?? 'NULL (throws no stream url)'}');

        // The protobuf path the streams endpoint uses (works for both feeds).
        final printable = <String>[];
        var cur = '';
        for (final b in res.body) {
          if (b >= 32 && b < 127) {
            cur += String.fromCharCode(b);
          } else {
            if (cur.length > 8) printable.add(cur);
            cur = '';
          }
        }
        if (cur.length > 8) printable.add(cur);
        final cands = printable
            .map((p) => decodeStreamUrl(p))
            .where((d) => d.startsWith('http'))
            .toList();
        print('  decodeStreamUrl    -> ${cands.isEmpty ? 'NONE' : cands.join(' | ')}');
        print('  rb-session header  -> ${res.headers['rb-session'] ?? res.headers['Rb-Session'] ?? '(none)'}');
        if (found != null) break;
      }
    }
  }, timeout: const Timeout(Duration(minutes: 2)));
}
