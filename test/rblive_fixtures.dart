/// Hand-rolled protobuf encoders for tests.
///
/// The provider has no `.proto`, so service tests build the exact wire shape the
/// API returns (see `docs/RBLIVE_SPORTS_PLAN.md` §3) instead of mocking objects.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:tmovies_flutter/services/sports/rblive_crypto.dart';
import 'package:tmovies_flutter/services/sports/rblive_service.dart';

List<int> _varint(int value) {
  final out = <int>[];
  var v = value;
  while (true) {
    final b = v & 0x7F;
    v >>= 7;
    if (v != 0) {
      out.add(b | 0x80);
    } else {
      out.add(b);
      return out;
    }
  }
}

List<int> _key(int field, int wire) => _varint((field << 3) | wire);

/// varint field (wire type 0).
List<int> pbInt(int field, int value) => [..._key(field, 0), ..._varint(value)];

/// length-delimited field (wire type 2) carrying raw bytes.
List<int> pbRaw(int field, List<int> bytes) =>
    [..._key(field, 2), ..._varint(bytes.length), ...bytes];

/// length-delimited field carrying a UTF-8 string.
List<int> pbStr(int field, String value) => pbRaw(field, utf8.encode(value));

/// Wrap a payload in the `PBResponse` envelope (data = field 10).
Uint8List envelope(List<int> data, {int code = 200, String message = 'Success'}) =>
    Uint8List.fromList([
      ...pbInt(2, code),
      ...pbStr(3, message),
      ...pbRaw(10, data),
    ]);

/// One match exactly as `/sfverx/api/match/live` returns it.
List<int> matchBlock({
  required int id,
  required int sportType,
  required int startMs,
  required String title,
  String league = '',
  String? homeTeam,
  String? awayTeam,
  int? status,
}) {
  final out = <int>[
    ...pbInt(1, id),
    ...pbInt(2, sportType),
    ...pbInt(3, startMs),
  ];
  if (status != null) out.addAll(pbInt(4, status));
  if (league.isNotEmpty) {
    out.addAll(pbRaw(10, [...pbInt(1, 1), ...pbRaw(3, pbStr(2, league))]));
  }
  out.addAll(pbRaw(30, pbStr(2, title)));
  for (final team in [homeTeam, awayTeam]) {
    if (team == null) continue;
    out.addAll(pbRaw(30, pbRaw(10, [...pbInt(1, 1), ...pbRaw(3, pbStr(2, team))])));
  }
  return out;
}

/// A `/sfverx/api/match/detail` body with [feeds] streams.
Uint8List matchDetail({
  required int matchId,
  required int sportType,
  required List<({int id, String name, int siteType})> feeds,
}) {
  final data = <int>[
    ...pbRaw(1, matchBlock(id: matchId, sportType: sportType, startMs: 0, title: 'x vs y')),
    for (final f in feeds)
      ...pbRaw(2, [
        ...pbInt(1, f.id),
        ...pbInt(2, sportType),
        ...pbStr(3, f.name),
        ...pbInt(9, f.siteType),
        ...pbInt(50, matchId),
      ]),
  ];
  return envelope(data);
}

/// A `/api/stream/detail` body whose stream carries [url] ciphered the way the
/// provider sends it (ROT47 with an 8-character prefix).
Uint8List streamDetail({required int streamId, required String name, required String url}) {
  final cipher = rot47('PREFIX00$url');
  final data = [
    ...pbRaw(2, [
      ...pbInt(1, streamId),
      ...pbStr(3, name),
      ...pbStr(4, cipher),
      ...pbInt(9, 2001),
    ]),
  ];
  return envelope(data);
}

/// A fake transport: route → response, with unknown paths answering 404.
RbFetch routeFetch(
  Map<String, RbHttpResponse Function()> routes, {
  List<String>? calls,
  Set<String> downHosts = const {},
}) {
  return (url, {headers}) async {
    calls?.add(url);
    for (final host in downHosts) {
      if (url.startsWith(host)) return RbHttpResponse(status: 503, body: Uint8List(0));
    }
    for (final entry in routes.entries) {
      if (url.startsWith(entry.key)) return entry.value();
    }
    return RbHttpResponse(status: 404, body: Uint8List(0));
  };
}


/// Convenience: a 200 response carrying [body].
RbHttpResponse ok(Uint8List body, {Map<String, String> headers = const {}}) =>
    RbHttpResponse(status: 200, body: body, headers: headers);
