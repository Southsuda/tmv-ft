// ─────────────────────────────────────────────────────────────────────────────
// rb_api_server.dart — ALL-IN-ONE RB Live API   (PURE DART, no Flutter)
//
//   dart run tool/rb_api_server.dart [--port N] [--host H]
//
//  Match info   match list · match detail · events · statistic · trend ·
//               lineup · analysis · count · schedule · odds · league* · channel
//               known RbMatch fields + tolerant raw protobuf dump + string scan
//  Streams      per match, BOTH kinds resolved + relayed as plain HLS:
//    /hedy/     → token-<enCbcStr(rbSession)>   (CTR+NoPadding, 'b'/'a' marker)
//    /super/    → token-<encodeStreamTokenA> + CSL rewrite   (existing method)
//    relay out   /relay/hedy/…   /relay/super/…   (+ -seg)
// ─────────────────────────────────────────────────────────────────────────────

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart'
    show AESEngine, CTRStreamCipher, KeyParameter, ParametersWithIV;

// ═══════════════════════════════════════════════════════════════════════════
// small utils
// ═══════════════════════════════════════════════════════════════════════════

/// ROT47 (involution over printable ASCII 33..126).
String rot47(String input) {
  final units = input.codeUnits;
  final out = List<int>.filled(units.length, 0);
  for (var i = 0; i < units.length; i++) {
    final c = units[i];
    out[i] = (c >= 33 && c < 127) ? ((c - 33 + 47) % 94) + 33 : c;
  }
  return String.fromCharCodes(out);
}

String decodeStreamUrl(String raw) {
  final trimmed = raw.trim();
  if (trimmed.length <= 8) return '';
  return rot47(trimmed).substring(8);
}

String jsEncodeComponent(String s) {
  const unreserved = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*\'()';
  final out = StringBuffer();
  for (final b in utf8.encode(s)) {
    final ch = String.fromCharCode(b);
    if (unreserved.contains(ch)) { out.write(ch); } else {
      out.write('%'); out.write(b.toRadixString(16).toUpperCase().padLeft(2, '0'));
    }
  }
  return out.toString();
}

// ═══════════════════════════════════════════════════════════════════════════
// protobuf (ported from repo rblive_proto.dart; tolerant reader)
// ═══════════════════════════════════════════════════════════════════════════

class PbField {
  const PbField(this.number, this.wireType, this.value);
  final int number;   // field number
  final int wireType; // 0 varint ·1 fixed64 ·2 bytes ·5 fixed32
  final Object value;
}

class PbFormatException implements Exception {
  const PbFormatException(this.message);
  final String message;
  @override
  String toString() => 'PbFormatException: $message';
}

int _varint(Uint8List b, int i) {
  var result = 0; var shift = 0;
  while (true) {
    if (i >= b.length) throw const PbFormatException('truncated varint');
    final byte = b[i++];
    result |= (byte & 0x7F) << shift;
    if (byte & 0x80 == 0) return result;
    shift += 7;
    if (shift > 63) throw const PbFormatException('varint too long');
  }
}

int _varintLength(Uint8List b, int start) {
  var i = start;
  while (i < b.length && (b[i] & 0x80) != 0) { i++; }
  return i - start + 1;
}

List<PbField> pbDecode(Uint8List bytes) {
  final out = <PbField>[]; var i = 0;
  while (i < bytes.length) {
    final key = _varint(bytes, i); i += _varintLength(bytes, i);
    final number = key >> 3; final wire = key & 7;
    switch (wire) {
      case 0:
        final start = i; final value = _varint(bytes, i); i += _varintLength(bytes, start);
        out.add(PbField(number, wire, value));
      case 1:
        if (i + 8 > bytes.length) throw const PbFormatException('truncated fixed64');
        out.add(PbField(number, wire, bytes.sublist(i, i + 8))); i += 8;
      case 2:
        final len = _varint(bytes, i); i += _varintLength(bytes, i);
        if (i + len > bytes.length) throw const PbFormatException('truncated bytes');
        out.add(PbField(number, wire, bytes.sublist(i, i + len))); i += len;
      case 5:
        if (i + 4 > bytes.length) throw const PbFormatException('truncated fixed32');
        out.add(PbField(number, wire, bytes.sublist(i, i + 4))); i += 4;
      default:
        throw PbFormatException('unsupported wire type $wire');
    }
  }
  return out;
}

int? pbInt(List<PbField> fields, int number) {
  for (final f in fields.reversed) { if (f.number == number && f.wireType == 0) return f.value as int; } return null;
}
String? pbString(List<PbField> fields, int number) {
  for (final f in fields.reversed) {
    if (f.number == number && f.wireType == 2) { try { return utf8.decode(f.value as Uint8List); } catch (_) { return null; } }
  } return null;
}
Uint8List? pbBytes(List<PbField> fields, int number) {
  for (final f in fields.reversed) { if (f.number == number && f.wireType == 2) return f.value as Uint8List; } return null;
}
List<List<PbField>> pbMessages(List<PbField> fields, int number) {
  final out = <List<PbField>>[];
  for (final f in fields) {
    if (f.number != number || f.wireType != 2) continue;
    try { out.add(pbDecode(f.value as Uint8List)); } on PbFormatException { /* drop */ }
  } return out;
}
List<PbField>? pbMessage(List<PbField> fields, int number) { final all = pbMessages(fields, number); return all.isEmpty ? null : all.last; }

// PBResponse envelope
class RbEnvelope {
  RbEnvelope({this.code, this.message = '', Uint8List? data}) : data = data ?? Uint8List(0);
  final int? code; final String message; final Uint8List data;
  bool get ok => code == null || code == 0 || code == 200;
  static RbEnvelope decode(Uint8List bytes) {
    try { final f = pbDecode(bytes);
      return RbEnvelope(code: pbInt(f, 2), message: pbString(f, 3) ?? '', data: pbBytes(f, 10) ?? Uint8List(0));
    } on PbFormatException { return RbEnvelope(code: -1, message: 'unparseable response'); }
  }
}

// ── match list ───────────────────────────────────────────────────────────────
class RbMatch {
  const RbMatch({required this.id, required this.sportType, required this.startMs, required this.title,
      this.status, this.league = '', this.leagueLogo = '', this.country = '',
      this.homeName = '', this.awayName = '', this.homeLogo = '', this.awayLogo = ''});
  final int id; final int sportType; final int startMs; final String title; final int? status;
  final String league; final String leagueLogo; final String country;
  final String homeName; final String awayName; final String homeLogo; final String awayLogo;
  // PBMatchStatus (rb_out/common/proto/common/PBMatchStatus) — RB's own values:
  //   MS_COMING=0 · MS_LIVE=10 · MS_FTB_*=100..105 · MS_BSK_*=200..214 · …_LIVE=300..9000
  //   MS_FINISH=10000 · MS_CANCEL=10001 · MS_CUT=10002 · MS_TBD=10101
  //   MS_SUSPEND=10102 · MS_POSTPONE=10103 · MS_DELETED=10404
  // RB app drops status >= MS_FINISH from its home/live lists client-side
  // (HomeViewModel.filterData / updateLiveNumber) — api/match/live still
  // returns them, so the server must apply the same filter.
  bool get finished => status != null && status! >= 10000;
  bool get inPlay => !finished && (status ?? 0) > 0; // 0 < status < MS_FINISH
  bool get noFeeds => finished; // finished/cancelled matches lose their feeds
  bool get started => DateTime.now().millisecondsSinceEpoch >= startMs;
  // same three buckets the RB app renders: live · upcoming (MS_COMING) · ended
  String get phase { if (finished) return 'ended'; return started ? 'live' : 'upcoming'; }
  String get statusName { final s = status ?? 0;
    if (s == 0) return 'coming'; if (s == 10) return 'live';
    if (s >= 10000) { switch (s) {
      case 10000: return 'finish'; case 10001: return 'cancel'; case 10002: return 'cut';
      case 10101: return 'tbd'; case 10102: return 'suspend'; case 10103: return 'postpone';
      case 10404: return 'deleted'; default: return 'ended'; } }
    if (s >= 100 && s <= 105) return 'ftb-inplay'; if (s >= 200 && s <= 214) return 'bsk-inplay';
    return 'inplay'; }

  static RbMatch? fromFields(List<PbField> f) {
    final id = pbInt(f, 1); if (id == null) return null;
    final sportType = pbInt(f, 2) ?? 0; final startMs = pbInt(f, 3) ?? 0;
    var league = ''; var leagueLogo = ''; var country = '';
    final leagueMsg = pbMessage(f, 10);
    if (leagueMsg != null) {
      league = _nestedName(leagueMsg, 3) ?? '';
      leagueLogo = normalizeLogo(pbString(leagueMsg, 4) ?? '');
      final countryMsg = pbMessage(leagueMsg, 80);
      if (countryMsg != null) country = _nestedName(countryMsg, 3) ?? '';
    }
    var title = ''; final teams = <_RbTeam>[];
    for (final block in pbMessages(f, 30)) {
      final inline = pbString(block, 2);
      if (inline != null && inline.trim().isNotEmpty) { title = inline.trim(); continue; }
      final teamMsg = pbMessage(block, 10);
      if (teamMsg != null) { final t = _RbTeam.fromFields(teamMsg); if (t != null) teams.add(t); }
    }
    if (title.isEmpty && teams.length >= 2) title = '${teams[0].name} vs ${teams[1].name}';
    if (title.isEmpty) return null;
    return RbMatch(id: id, sportType: sportType, startMs: startMs, title: title, status: pbInt(f, 4),
      league: league, leagueLogo: leagueLogo, country: country,
      homeName: teams.isNotEmpty ? teams[0].name : '', awayName: teams.length > 1 ? teams[1].name : '',
      homeLogo: teams.isNotEmpty ? teams[0].logo : '', awayLogo: teams.length > 1 ? teams[1].logo : '');
  }
  static String? _nestedName(List<PbField> parent, int number) { final m = pbMessage(parent, number); return m == null ? null : pbString(m, 2); }
}

class _RbTeam {
  const _RbTeam(this.name, this.logo); final String name; final String logo;
  static _RbTeam? fromFields(List<PbField> f) {
    final nameMsg = pbMessage(f, 3); final name = nameMsg == null ? '' : (pbString(nameMsg, 2) ?? '');
    if (name.isEmpty) return null;
    var logo = pbString(f, 4) ?? '';
    if (logo.isEmpty) { final lm = pbMessage(f, 4); if (lm != null) { final p = pbString(lm, 7) ?? ''; final fn = pbString(lm, 12) ?? ''; if (p.isNotEmpty && fn.isNotEmpty) logo = '$p$fn'; } }
    return _RbTeam(name, normalizeLogo(logo));
  }
}
String normalizeLogo(String raw) { var s = raw.trim(); if (s.isEmpty) return ''; if (s.startsWith('//')) return 'https:$s'; if (s.startsWith('/')) s = s.substring(1); if (s.startsWith('http')) return s; return 'https://$s'; }

// ── streams ──────────────────────────────────────────────────────────────────
class RbStream {
  const RbStream({required this.id, required this.name, required this.siteType, this.matchId = 0, this.cipherUrl = ''});
  final int id; final String name; final int siteType; final int matchId; final String cipherUrl;
  static RbStream? fromFields(List<PbField> f) { final id = pbInt(f, 1); if (id == null) return null;
    return RbStream(id: id, name: (pbString(f, 3) ?? '').trim(), siteType: pbInt(f, 9) ?? 0, matchId: pbInt(f, 50) ?? 0, cipherUrl: pbString(f, 4) ?? ''); }
  static List<RbStream> listFromData(Uint8List data) { final out = <RbStream>[];
    try { for (final b in pbMessages(pbDecode(data), 2)) { final s = fromFields(b); if (s != null) out.add(s); } } on PbFormatException { return const []; } return out; }
}
class RbStreamDetail { const RbStreamDetail({this.stream, this.session = ''}); final RbStream? stream; final String session;
  static RbStreamDetail decode(Uint8List body, Map<String, String> headers) { var session = ''; headers.forEach((k, v) { if (k.toLowerCase() == 'rb-session') session = v; });
    RbStream? stream; try { final data = RbEnvelope.decode(body).data; if (data.isNotEmpty) { final blocks = pbMessages(pbDecode(data), 2); if (blocks.isNotEmpty) stream = RbStream.fromFields(blocks.first); } } on PbFormatException { stream = null; } return RbStreamDetail(stream: stream, session: session); } }

// ═══════════════════════════════════════════════════════════════════════════
// tokens
// ═══════════════════════════════════════════════════════════════════════════

const _kTokenKey = 'a7981cc9eb2f4d19dcfea57b101ecd89'; // 32 ASCII bytes → AES-256
const _kTokenIv = '8017d3a8f1400d2f'; // 16 ASCII bytes

CTRStreamCipher _ctr(bool encrypt) {
  final key = Uint8List.fromList(utf8.encode(_kTokenKey));
  final iv = Uint8List.fromList(utf8.encode(_kTokenIv));
  return CTRStreamCipher(AESEngine())..init(encrypt, ParametersWithIV(KeyParameter(key), iv));
}

Uint8List _aesCtr(Uint8List input) { final out = Uint8List(input.length); _ctr(true).processBytes(input, 0, input.length, out, 0); return out; }

/// `/super/` token `encodeStreamTokenA`.
String encodeStreamTokenA(String rbSession) {
  final inp = Uint8List.fromList(utf8.encode(rbSession));
  final out = _aesCtr(inp);
  return '${Uri.encodeComponent(base64.encode(out))}a';
}

/// `/hedy/` token `enCbcStr`.
String enCbcStr(Object? bv) {
  if (bv == null) return '';
  final bw = bv is String; final bx = bw ? bv as String : jsonEncode(bv); if (bx.isEmpty) return '';
  final out = _aesCtr(Uint8List.fromList(utf8.encode(bx)));
  final by = base64.encode(out);
  if (bw && bx.length >= 36 && bx[14] == '7') {
    final z = by.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '.');
    return jsEncodeComponent(z) + 'b';
  }
  return jsEncodeComponent(by) + 'a';
}

String getSignedStreamUrlHedy({required String decUrl, required String rbSession}) {
  final bz = Uri.parse(decUrl); final origin = '${bz.scheme}://${bz.authority}';
  return origin + '/token-' + enCbcStr(rbSession) + bz.path + (bz.hasQuery ? '?${bz.query}' : '');
}

String? findStreamUrl(Uint8List buf) {
  final printable = <String>[]; var cur = '';
  for (final byte in buf) { if (byte >= 32 && byte < 127) { cur += String.fromCharCode(byte); } else { if (cur.length > 8) printable.add(cur); cur = ''; } }
  if (cur.length > 8) printable.add(cur);
  final re = RegExp(r'^https?://[^\s"' + "'" + r']*?\.m3u8', caseSensitive: false);
  // `substring(8)` must be guarded: a printable run shorter than 8 chars at the
  // tail (or a run without the URL) used to throw RangeError, which the relay
  // swallowed as "resolve failed" — every such feed died even though it resolves.
  for (final p in printable) { for (var i = 0; i < p.length; i++) { final rot = rot47(p.substring(i)); if (rot.length < 8) break; final sliced = rot.substring(8); if (!sliced.startsWith('http')) continue; final m = re.firstMatch(sliced); if (m != null) return m.group(0); } } return null;
}

// ═══════════════════════════════════════════════════════════════════════════
// CSL (ported from repo rblive_csl.dart)
// ═══════════════════════════════════════════════════════════════════════════

String bruDecode(String value) {
  if (value.length <= 8) return '';
  final cut = Uri.decodeComponent(value.substring(8));
  final rot13 = String.fromCharCodes(cut.codeUnits.map((c) {
    if (c >= 65 && c <= 90) return ((c - 65 + 13) % 26) + 65; if (c >= 97 && c <= 122) return ((c - 97 + 13) % 26) + 97; return c; }));
  try { return utf8.decode(base64.decode(base64.normalize(rot13)), allowMalformed: true); } catch (_) { return ''; }
}
class CslSegmentTarget { const CslSegmentTarget({required this.host, required this.path, required this.timeoutSeconds}); final String host; final String path; final double timeoutSeconds; String get url => 'https://$host$path'; }
CslSegmentTarget? cslTargetFrom(String playlistUri) {
  final uri = Uri.tryParse(playlistUri); if (uri == null) return null; final q = uri.queryParameters;
  final hostRaw = bruDecode(q['_ctump'] ?? ''); final path = bruDecode(q['_ctuph'] ?? ''); if (hostRaw.isEmpty || path.isEmpty) return null;
  final at = hostRaw.lastIndexOf('@'); final host = at >= 0 ? hostRaw.substring(at + 1) : hostRaw; if (host.isEmpty || !path.startsWith('/')) return null;
  final timeout = double.tryParse(bruDecode(q['_ctutt'] ?? '')) ?? 2.5; return CslSegmentTarget(host: host, path: path, timeoutSeconds: timeout);
}
String rewriteLivePlaylist(String body, String Function(String uri) map) { final out = StringBuffer();
  for (final raw in const LineSplitter().convert(body)) { final line = raw.trim(); if (line.isEmpty) continue;
    if (line.startsWith('#EXT-X-KEY') || line.startsWith('#EXT-X-MAP')) { out.writeln(line.replaceAllMapped(RegExp('URI="([^"]+)"'), (m) => 'URI="${map(m.group(1)!)}"')); continue; }
    if (line.startsWith('#')) { out.writeln(line); continue; } out.writeln(map(line)); } return out.toString(); }

// ═══════════════════════════════════════════════════════════════════════════
// shared transport
// ═══════════════════════════════════════════════════════════════════════════

class RResp { const RResp(this.status, this.body, this.headers, [this.url = '']); final int status; final Uint8List body; final Map<String, String> headers; final String url; bool get ok => status >= 200 && status < 400; }

final _dio = Dio(BaseOptions(responseType: ResponseType.bytes, validateStatus: (_) => true, connectTimeout: const Duration(seconds: 8), receiveTimeout: const Duration(seconds: 12)));

Future<RResp> _fetchRaw(String url, {Map<String, String>? headers, String? range}) async {
  try { final res = await _dio.get<List<int>>(url, options: Options(headers: {...?headers, if (range != null) 'Range': range}, responseType: ResponseType.bytes, validateStatus: (_) => true));
    return RResp(res.statusCode ?? 0, res.data == null ? Uint8List(0) : Uint8List.fromList(res.data!), {for (final e in res.headers.map.entries) e.key: e.value.isEmpty ? '' : e.value.first}, url);
  } catch (e) { stderr.writeln('[fetch] ${url.length > 120 ? url.substring(0, 120) : url}… $e'); return RResp(0, Uint8List(0), const {}); }
}

const rbOrigin = 'https://www.rbtv77.com'; const rbLanguage = '0';
const siteTypeHedy = '2001'; const hedyContinent = 'AS'; const hedyCountry = 'ID'; const hedyDigit = 'seth'; const hedyDigitSnd = 'snd';
const playerReferer = 'https://morgan01bp.l3qeezeachv2i683fast.cfd/';
const hlsUserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/158.0.0.0 Safari/537.36';
const rbUserAgent = 'rbapp/--dg-snd-app-30323/3.0.323/android_35_15/google_Pixel_8_arm64-v8a/Asia_Kuala_Lumpur/en';

const rbHosts = ['https://apis-data10.tcllu137fien.ru','https://apis-data11.tcllu137fien.ru','https://apis-data9.tcllu137fien.ru','https://apis-data10.tcpwe138stya.ru'];
final apiHeaders = {'User-Agent': rbUserAgent, 'Origin': rbOrigin, 'Accept': 'application/x-protobuf,*/*'};

String? _host; List<String> get _hostOrder => _host == null ? rbHosts : [_host!, ...rbHosts.where((h) => h != _host)];

Future<RResp?> _get(String path, {Map<String, String>? extraParams}) async {
  final sep = path.contains('?') ? '&' : '?';
  final extra = (extraParams == null || extraParams.isEmpty) ? '' : sep + extraParams.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&');
  for (final host in _hostOrder) { final url = '$host$path$extra';
    final res = await _fetchRaw(url, headers: apiHeaders); if (res.ok) { _host = host; return res; } stderr.writeln('[api] $host$path -> ${res.status}'); }
  return null;
}

// ── rb-headers from api/common/params (for /super/ CDN fronts) ───────────────
Map<String, String>? _rbHeadersCache; int _rbHeadersAt = 0;
Future<Map<String, String>> _loadRbHeaders() async {
  final at = DateTime.now().millisecondsSinceEpoch;
  if (_rbHeadersCache != null && at - _rbHeadersAt < 30 * 60 * 1000) return _rbHeadersCache!;
  const paramHosts = ['https://apis-data10.tcllu137fien.ru','https://apis-data11.tcllu137fien.ru','https://apis-data9.tcllu137fien.ru'];
  for (final host in paramHosts) {
    try { final res = await _fetchRaw('$host/api/common/params', headers: {'User-Agent': 'okhttp/4.9.0', 'Origin': 'https://www.rbtv77.com'});
      if (res.body.length < 1000) continue; final all = jsonDecode(rot47(utf8.decode(res.body, allowMalformed: true))) as Map<String, dynamic>;
      final v3 = all['common:p2p:v3']; if (v3 is! String) continue; final cfg = jsonDecode(v3) as Map<String, dynamic>;
      final basic = cfg['basicConfig']; final out = <String, String>{}; if (basic is Map && basic['rbHeaders'] is Map) { (basic['rbHeaders'] as Map).forEach((k, v) { if (v is String && v.isNotEmpty) out['$k'] = v; }); }
      if (out.isEmpty) continue; _rbHeadersCache = out; _rbHeadersAt = at; return out;
    } catch (_) { /* next */ } } return _rbHeadersCache ?? {}; }

// ═══════════════════════════════════════════════════════════════════════════
// match + feeds + streams
// ═══════════════════════════════════════════════════════════════════════════

Future<Map<String, dynamic>> matchScore(int matchId, int sportType) async {
  final res = await _get(
      '/sfverx/api/match/event?matchId=$matchId&language=$rbLanguage&sportType=$sportType&stream=true');
  final empty = {'matchId': matchId, 'sportType': sportType, 'score': null, 'scoreRaw': null,
      'scoreHome': null, 'scoreAway': null, 'scoreEventType': null, 'scoreMinute': null, 'scoreSide': null,
      'scoreSource': 'api/match/event field5 `score` (latest non-empty in event order)', 'available': false};
  if (res == null) return empty;
  final env = RbEnvelope.decode(res.body); if (!env.ok || env.data.isEmpty) return empty;
  String? raw; int? eType; var minute; int? side;
  try {
    for (final e in pbDecode(env.data)) {
      if (e.number != 1 || e.wireType != 2) continue;
      final ev = pbDecode(e.value as Uint8List); if (ev.isEmpty) continue;
      // field map (recovered from PBDataMatchEvent): 1 match·2 team·3 eventType·4 minute·5 score·6 desc·7 side·8 scorer…
      String? scoreStr;
      for (final f in ev) { if (f.number == 5 && f.wireType == 2) { try { scoreStr = utf8.decode(f.value as Uint8List); } catch (_) { scoreStr = null; } } }
      if (scoreStr != null && scoreStr.trim().isNotEmpty) {
        raw = scoreStr.trim();
        for (final f in ev) { if (f.number == 3 && f.wireType == 0) eType = f.value as int; }
        for (final f in ev) { if (f.number == 4 && f.wireType == 2) { try { minute = utf8.decode(f.value as Uint8List); } catch (_) { /* */ } } }
        for (final f in ev) { if (f.number == 4 && f.wireType == 0) minute = f.value; }
        for (final f in ev) { if (f.number == 7 && f.wireType == 0) side = f.value as int; }
      }
    }
  } on PbFormatException { /* */ }
  if (raw == null) return empty;
  int? home; int? away;
  final m = RegExp(r'^\s*(\d+)\s*[-:]\s*(\d+)\s*$').firstMatch(raw);
  if (m != null) { home = int.tryParse(m.group(1)!); away = int.tryParse(m.group(2)!); }
  return {
    'matchId': matchId, 'sportType': sportType, 'score': raw, 'scoreRaw': raw,
    'scoreHome': home, 'scoreAway': away, 'scoreEventType': eType, 'scoreMinute': minute, 'scoreSide': side,
    'scoreSource': 'api/match/event field5 `score` (latest non-empty in event order)', 'available': true,
  };
}

Future<List<RbMatch>> _matchesForType(int sportType) async { final res = await _get('/sfverx/api/match/live?language=$rbLanguage&sportType=$sportType&stream=true'); if (res == null) return const []; final env = RbEnvelope.decode(res.body); if (!env.ok || env.data.isEmpty) return const [];
  final out = <RbMatch>[]; try { for (final block in pbMessages(pbDecode(env.data), 1)) { final m = RbMatch.fromFields(block); if (m != null && m.sportType == 0) continue; if (m != null) out.add(m); } } on PbFormatException catch (e) { stderr.writeln('[match list] $e'); } return out; }

Map<String, dynamic> matchJson(RbMatch m) => {'matchId': m.id, 'sportType': m.sportType, 'startMs': m.startMs, 'startAt': DateTime.fromMillisecondsSinceEpoch(m.startMs, isUtc: true).toIso8601String(), 'started': m.started, 'noFeeds': m.noFeeds, 'status': m.status, 'statusName': m.statusName, 'finished': m.finished, 'inPlay': m.inPlay, 'phase': m.phase, 'title': m.title, 'league': m.league, 'leagueLogo': m.leagueLogo, 'country': m.country, 'homeTeam': m.homeName, 'awayTeam': m.awayName, 'homeLogo': m.homeLogo, 'awayLogo': m.awayLogo};

// null = RB unreachable (caller must not treat that as "no streams")
Future<List<RbStream>?> _feedsForOrNull(int matchId, int sportType) async { final res = await _get('/sfverx/api/match/detail?matchId=$matchId&language=$rbLanguage&sportType=$sportType&stream=true'); if (res == null) return null; final env = RbEnvelope.decode(res.body); if (!env.ok || env.data.isEmpty) return const []; try { return RbStream.listFromData(env.data); } on PbFormatException { return const []; } }
Future<List<RbStream>> _feedsFor(int matchId, int sportType) async => await _feedsForOrNull(matchId, sportType) ?? const [];

// ── stale resolution ──────────────────────────────────────────────────────────
// RB sometimes never updates a match's status (stays MS_COMING=0) after it ends,
// so it would sit in "live" forever. Its streams are pulled at FT though, so a
// started status-0 match whose feed list is empty is over (verified: 8/8 stale
// matches → 0 feeds, live ones still had feeds). RB's own app cannot tell — it
// shows them as "coming". Cached + bounded so list polling stays cheap.
class _FeedProbe { const _FeedProbe(this.ended, this.at); final bool ended; final DateTime at; }
final Map<int, _FeedProbe> _feedProbes = <int, _FeedProbe>{};
const Duration _probeTtl = Duration(seconds: 120);
const Duration _staleGrace = Duration(minutes: 20);   // feeds may not be published yet right after KO

Future<bool> _staleEnded(RbMatch m) async {
  if (m.finished) return true;
  final age = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(m.startMs));
  if (age < _staleGrace) return false;
  final cached = _feedProbes[m.id];
  if (cached != null && DateTime.now().difference(cached.at) < _probeTtl) return cached.ended;
  final feeds = await _feedsForOrNull(m.id, m.sportType);
  if (feeds == null) return cached?.ended ?? false;          // RB unreachable → keep last guess
  final ended = feeds.isEmpty;
  _feedProbes[m.id] = _FeedProbe(ended, DateTime.now());
  if (_feedProbes.length > 500) _feedProbes.remove(_feedProbes.keys.first);
  return ended;
}

String kindOf(String url) { if (url.contains('/hedy/')) return 'hedy'; if (url.contains('/super/')) return 'super'; if (url.contains('.m3u8') || url.contains('mpegurl')) return 'hls'; return 'other'; }

class FeedOut { FeedOut({required this.id, required this.name, required this.kind, required this.url, required this.session, required this.siteType, this.playable, this.note}); final int id; final String name; final String kind; final String url; final String session; final int siteType; bool? playable; String? note; }

Future<FeedOut?> _resolveOne(int matchId, int sportType, RbStream feed) async { final res = await _get('/api/stream/detail?matchId=$matchId&sportType=$sportType&streamId=${feed.id}&siteType=${feed.siteType}&digit=$hedyDigitSnd&withOriginal=true'); if (res == null) return null;
  final detail = RbStreamDetail.decode(res.body, res.headers); final cipher = (detail.stream?.cipherUrl.isNotEmpty ?? false) ? detail.stream!.cipherUrl : feed.cipherUrl; final url = decodeStreamUrl(cipher); if (url.isEmpty) return null;
  return FeedOut(id: feed.id, name: feed.name.isEmpty ? 'Feed ${feed.id}' : feed.name, kind: kindOf(url), url: url, session: detail.session, siteType: feed.siteType); }

// ═══════════════════════════════════════════════════════════════════════════
// relays
// ═══════════════════════════════════════════════════════════════════════════

class _Seg { _Seg(this.url, this.headers); final String url; final Map<String, String> headers; }

// /super/ fronts (mirrors repo RbLiveProxy)
const cdnBlob = '33624q9snUE0pQbiY3EmAmphZ3umqT0lYz9hMD%3D%3D';
const cdnPrefix = '/cfall/s2001/v3b/$cdnBlob';
const rbLiveUserAgent = 'Mozilla/5.0 (Linux; Android 14; CPH2747) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/128.0.0.0 Mobile Safari/537.36';
const seedFronts = ['fhlsport550.tbak163cluk.xyz','yehudi.cfl202prol.xyz','norris.cfl202prol.xyz'];

class SuperRelay {
  SuperRelay({required this.key, required this.matchId, required this.streamId, required this.sportType, required this.feedPath, required this.session, required this.siteType});
  final String key; final int matchId; final int streamId; final int sportType; String feedPath; String session; int siteType;
  final List<String> _fronts = [...seedFronts]; final Map<int, _Seg> _segments = {}; int _nextId = 1; String? _activeFront;
  Map<String, String> _headers = const {}; bool _headersLoaded = false; String? get activeFront => _activeFront; DateTime lastUsed = DateTime.now();

  Future<void> _loadHeaders() async { if (_headersLoaded) return; _headersLoaded = true; final rb = await _loadRbHeaders(); _headers = {'User-Agent': rbLiveUserAgent, 'rb-session': session, ...rb}; }
  String _signedUrl(String front) => 'https://$front/token-${encodeStreamTokenA(session)}$cdnPrefix$feedPath';
  Future<RResp?> _fetchPlaylistRaw() async { for (final front in List<String>.of(_fronts)) { final res = await _fetchRaw(_signedUrl(front), headers: _headers); if (res.ok && utf8.decode(res.body, allowMalformed: true).contains('#EXTM3U')) { _activeFront = front; return res; } } return null; }

  Future<bool> _reResolve() async { final res = await _get('/api/stream/detail?matchId=$matchId&sportType=$sportType&streamId=$streamId&siteType=$siteType&digit=$hedyDigitSnd&withOriginal=true'); if (res == null) return false; final detail = RbStreamDetail.decode(res.body, res.headers); if (detail.session.isNotEmpty) session = detail.session; _headers['rb-session'] = session; final c = detail.stream?.cipherUrl ?? ''; if (c.isNotEmpty) { final raw = decodeStreamUrl(c); final i = raw.indexOf('/super/'); if (i >= 0) feedPath = raw.substring(i); } return true; }

  Future<String?> servePlaylist(String selfBase) async { lastUsed = DateTime.now(); await _loadHeaders(); _headers['rb-session'] = session; var fetched = await _fetchPlaylistRaw(); if (fetched == null && await _reResolve()) fetched = await _fetchPlaylistRaw(); if (fetched == null) return null;
    final body = utf8.decode(fetched.body, allowMalformed: true); final baseUrl = fetched.url.isNotEmpty ? fetched.url : _signedUrl(_activeFront ?? _fronts.first);
    final rewritten = rewriteLivePlaylist(body, (uri) { final target = cslTargetFrom(uri); final absolute = target?.url ?? (Uri.tryParse(uri)?.hasScheme == true ? uri : Uri.parse(baseUrl).resolve(uri).toString()); if (target != null && !_fronts.contains(target.host)) _fronts.add(target.host); final id = _nextId++; _segments[id] = _Seg(absolute, _headers); return '$selfBase/relay/super-seg/$matchId/$streamId/$id'; });
    if (_segments.length > 400) { final keys = _segments.keys.toList()..sort(); for (final k in keys.take(_segments.length - 400)) { _segments.remove(k); } } return rewritten; }

  Future<RResp?> fetchSegment(int id, {String? range}) async { lastUsed = DateTime.now(); final seg = _segments[id]; if (seg == null) return null; return _fetchRaw(seg.url, headers: seg.headers, range: range); }
}

class HedyRelay {
  HedyRelay({required this.key, required this.matchId, required this.streamId, required this.sportType});
  final String key; final int matchId; final int streamId; final int sportType; String? _signedUrl; int _signedAt = 0; DateTime lastUsed = DateTime.now();

  Future<String> _resolveSigned() async { for (final api in [rbHosts[3], rbHosts[0]]) { try { final qs = {'streamId':'$streamId','siteType':siteTypeHedy,'continent':hedyContinent,'country':hedyCountry,'digit':hedyDigit,'matchId':'$matchId','sportType':'$sportType'}; final query = qs.entries.map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}').join('&'); final res = await _fetchRaw('$api/api/stream/detail?$query', headers: {'user-agent': hlsUserAgent, 'origin': 'https://www.fctv33go.quest', 'referer': 'https://www.fctv33go.quest/'}); if (!res.ok) continue; final rbSession = res.headers['rb-session'] ?? res.headers['Rb-Session'] ?? ''; final rawUrl = findStreamUrl(res.body); if (rawUrl == null) throw StateError('no stream url'); return getSignedStreamUrlHedy(decUrl: rawUrl, rbSession: rbSession); } catch (e) { stderr.writeln('[hedy] resolve failed matchId=$matchId streamId=$streamId api=$api $e'); } } throw StateError('resolve failed'); }

  Future<String> _ensureSigned(bool force) async { final s = _signedUrl; if (!force && s != null && DateTime.now().millisecondsSinceEpoch - _signedAt < 30000) return s; _signedUrl = await _resolveSigned(); _signedAt = DateTime.now().millisecondsSinceEpoch; return _signedUrl!; }

  Future<String?> servePlaylist(String selfBase) async { lastUsed = DateTime.now(); var url = await _ensureSigned(false); var up = await _fetchRaw(url, headers: {'user-agent': hlsUserAgent, 'referer': playerReferer}); if (up.status >= 400) { url = await _ensureSigned(true); up = await _fetchRaw(url, headers: {'user-agent': hlsUserAgent, 'referer': playerReferer}); } if (!up.ok) return null; final text = utf8.decode(up.body, allowMalformed: true); final baseUrl = up.url.isNotEmpty ? up.url : url;
    return text.split(RegExp(r'\r?\n')).map((line) { final t = line.trim(); if (t.isEmpty || t.startsWith('#')) return line; String abs; try { abs = Uri.parse(baseUrl).resolve(t).toString(); } catch (_) { return line; } return '$selfBase/relay/hedy-seg/$matchId/$streamId?u=${Uri.encodeComponent(abs)}'; }).join('\n'); }

  Future<RResp?> fetchSegment(String u) async { lastUsed = DateTime.now(); if (!(u.startsWith('http://') || u.startsWith('https://'))) return RResp(400, Uint8List(0), const {}); return _fetchRaw(u, headers: {'user-agent': hlsUserAgent, 'referer': playerReferer}); }
}

final _superRelays = <String, SuperRelay>{}; final _hedyRelays = <String, HedyRelay>{};

// ═══════════════════════════════════════════════════════════════════════════
// raw protobuf dump
// ═══════════════════════════════════════════════════════════════════════════

List<String> printableRuns(Uint8List buf, {int minLen = 4}) { final out = <String>[]; var cur = ''; for (final b in buf) { if (b >= 32 && b < 127) { cur += String.fromCharCode(b); } else { if (cur.length >= minLen) out.add(cur); cur = ''; } } if (cur.length >= minLen) out.add(cur); return out; }
List<String> rot47Runs(Uint8List buf, {int minLen = 8}) => printableRuns(buf, minLen: minLen).map(rot47).toList();

List<Map<String, dynamic>> pbDumpFields(List<PbField> fields, {int depth = 0}) { final out = <Map<String, dynamic>>[];
  for (final f in fields) { final entry = <String, dynamic>{'field': f.number, 'wire': f.wireType};
    if (f.wireType == 0) { entry['varint'] = f.value; } else if (f.wireType == 1) { entry['fixed64'] = base64.encode(f.value as Uint8List); } else if (f.wireType == 5) { entry['fixed32'] = base64.encode(f.value as Uint8List); } else if (f.wireType == 2) { final bytes = f.value as Uint8List; entry['len'] = bytes.length;
      String? str; try { str = utf8.decode(bytes); } catch (_) {} if (str != null && str.trim().isNotEmpty && str.runes.every((c) => c >= 32 && c < 127)) entry['string'] = str;
      if (depth < 7 && bytes.isNotEmpty) { try { final nested = pbDecode(bytes); if (nested.isNotEmpty) entry['nested'] = pbDumpFields(nested, depth: depth + 1); } catch (_) {} }
      final prints = printableRuns(bytes); if (prints.isNotEmpty) entry['printable'] = prints.take(8).toList(); if (depth < 4) { final r47 = rot47Runs(bytes); if (r47.isNotEmpty) entry['rot47'] = r47.take(8).toList(); } entry['base64'] = base64.encode(bytes.length > 512 ? bytes.sublist(0, 512) : bytes); } else { entry['value'] = f.value.toString(); } out.add(entry); } return out; }

Future<Map<String, dynamic>> apiRaw(String apiPath, Map<String, String> params) async { final res = await _get(apiPath, extraParams: params); if (res == null) return {'error': 'unreachable', 'apiPath': apiPath};
  final raw = res.body; RbEnvelope env; try { env = RbEnvelope.decode(raw); } catch (_) { env = RbEnvelope(code: -1); } var fields = <Map<String, dynamic>>[]; try { fields = pbDumpFields(pbDecode(raw)); } catch (_) {} var data = <Map<String, dynamic>>[]; String? dataErr; if (env.data.isNotEmpty) { try { data = pbDumpFields(pbDecode(env.data)); } catch (e) { dataErr = e.toString(); } }
  return {'apiPath': apiPath, 'params': params, 'envelope': {'code': env.code, 'message': env.message, 'ok': env.ok, 'dataLen': env.data.length}, 'fields': fields, 'data': data, if (dataErr != null) 'dataErr': dataErr, 'dataPrintable': printableRuns(env.data.isEmpty ? raw : env.data).take(40).toList(), 'dataRot47': rot47Runs(env.data.isEmpty ? raw : env.data).take(40).toList(), 'rawPrintable': printableRuns(raw).take(40).toList(), 'rawLen': raw.length}; }

const infoApis = <String, String>{
  'match-detail':'/api/match/detail',
  'event':'/api/match/event','events':'/api/match/event','trend':'/api/match/trend','statistic':'/api/match/statistic','statistics':'/api/match/statistic','stats':'/api/match/statistic','lineup':'/api/match/lineup','lineups':'/api/match/lineup','analysis':'/api/match/analysis','count':'/api/match/count','schedule':'/api/match/schedule','channel':'/api/channel/detail','channel-detail':'/api/channel/detail',
  'league':'/api/league/detail','league-detail':'/api/league/detail','league-season':'/api/league/season/list','league-season-list':'/api/league/season/list','league-matches':'/api/league/match/list','league-match-list':'/api/league/match/list','league-team-totals':'/api/league/team/total/list','league-player-totals':'/api/league/player/total/list','league-team-standing':'/api/league/team/standing/list','standings':'/api/league/team/standing/list','odds':'/api/odds/list','odds-list':'/api/odds/list','odds-detail':'/api/odds/detail',
};

// ═══════════════════════════════════════════════════════════════════════════
// feeds + relay registration
// ═══════════════════════════════════════════════════════════════════════════

String _base(HttpRequest req, String? relayBase) { if (relayBase != null && relayBase.isNotEmpty) return relayBase.replaceAll(RegExp(r'/+$'), ''); final h = req.headers.value('host') ?? '127.0.0.1'; return 'http://$h'; }
String? _superPathOf(String rawUrl) { final i = rawUrl.indexOf('/super/'); if (i < 0) return null; return rawUrl.substring(i); }

Map<String, dynamic> feedJson(FeedOut f, String matchId, int sportType, String relayBase) { String? relay;
  if (f.kind == 'super') { final path = _superPathOf(f.url); if (path != null && f.session.isNotEmpty) { final key = 'super-$matchId-${f.id}'; _superRelays[key] = SuperRelay(key: key, matchId: int.tryParse(matchId) ?? 0, streamId: f.id, sportType: sportType, feedPath: path, session: f.session, siteType: f.siteType); relay = '$relayBase/relay/super/$matchId/${f.id}/index.m3u8'; } }
  else if (f.kind == 'hedy') { final key = 'hedy-$matchId-${f.id}'; _hedyRelays[key] = HedyRelay(key: key, matchId: int.tryParse(matchId) ?? 0, streamId: f.id, sportType: sportType); relay = '$relayBase/relay/hedy/$matchId/${f.id}/index.m3u8?sportType=$sportType'; }
  return {'streamId': f.id, 'name': f.name, 'kind': f.kind, 'url': f.url, 'session': f.session.isEmpty ? null : f.session, 'siteType': f.siteType, 'relayUrl': relay, 'playableDirectly': f.kind == 'hls', if (f.playable != null) 'playable': f.playable, if (f.note != null) 'note': f.note}; }

Future<List<Map<String, dynamic>>> matchFeeds(int matchId, int sportType, String relayBase, {int maxFeeds = 50, bool probe = false}) async { final feeds = await _feedsFor(matchId, sportType); final capped = maxFeeds <= 0 ? feeds.toList() : feeds.take(maxFeeds).toList(); final out = <Map<String, dynamic>>[];
  final resolved = await Future.wait(capped.map((f) => _resolveOne(matchId, sportType, f))); for (final f in resolved) { if (f == null) continue; out.add(feedJson(f, '$matchId', sportType, relayBase)); }
  if (probe) { for (final j in out) { final relayUrl = j['relayUrl'] as String?; if (relayUrl != null) { try { final r = await _fetchRaw(relayUrl, headers: {'User-Agent': hlsUserAgent}); j['playable'] = r.ok && utf8.decode(r.body, allowMalformed: true).contains('#EXTM3U'); if (j['playable'] != true) j['note'] = 'relay playlist http ${r.status}'; } catch (_) { j['playable'] = false; } } } }
  out.sort((a, b) { final rankA = a['relayUrl'] != null ? 0 : 1; final rankB = b['relayUrl'] != null ? 0 : 1; return rankA.compareTo(rankB); }); return out; }

// ═══════════════════════════════════════════════════════════════════════════
// HTTP
// ═══════════════════════════════════════════════════════════════════════════

Future<void> sendJson(HttpResponse res, dynamic obj, [int status = 200]) async { final body = const JsonEncoder.withIndent('  ').convert(obj); res.statusCode = status; res.headers.contentType = ContentType.json; res.headers.set('Access-Control-Allow-Origin', '*'); res.write(body); await res.close(); }
Future<void> sendError(HttpResponse res, String msg, [int status = 400]) => sendJson(res, {'error': msg}, status);
Future<void> sendHls(HttpResponse res, String text) async { res.headers.contentType = ContentType('application', 'vnd.apple.mpegurl'); res.headers.set('Access-Control-Allow-Origin', '*'); res.headers.set('Cache-Control', 'no-cache'); res.write(text); await res.close(); }

Future<void> _proxyBody(HttpResponse res, RResp? up, String contentType) async { if (up == null || up.status == 0) { res.statusCode = 502; await res.close(); return; } res.statusCode = up.status; res.headers.set('Content-Type', contentType); res.headers.set('Access-Control-Allow-Origin', '*'); res.add(up.body); await res.close(); }

Future<void> _matchInfo(HttpResponse res, int matchId, int sportType, String name, Map<String, String> q, String matchIdStr) async { final api = infoApis[name]; if (api == null) return sendError(res, 'unknown info endpoint: $name', 404);
  final params = <String, String>{}; params.addAll(q); params['matchId'] = matchIdStr; params.putIfAbsent('sportType', () => '$sportType'); params.putIfAbsent('language', () => rbLanguage); params.putIfAbsent('stream', () => 'true'); params.remove('relayBase'); params.remove('maxFeeds'); params.remove('probe'); params.remove('includeStreams'); params.remove('includeDetail');
  final raw = await apiRaw(api, params); return sendJson(res, {'matchId': matchId, 'sportType': sportType, 'info': name, ...raw}); }

Future<void> _handle(HttpRequest req) async { final res = req.response; res.headers.set('Access-Control-Allow-Origin', '*'); res.headers.set('Access-Control-Allow-Headers', '*'); if (req.method == 'OPTIONS') { res.statusCode = 204; await res.close(); return; }
  final path = req.uri.path; final q = req.uri.queryParameters; final segs = path.split('/').where((s) => s.isNotEmpty).toList();
  try {
    if (path == '/health' || path == '/') { return sendJson(res, {'ok': true, 'service': 'rb-api-server', 'time': DateTime.now().toUtc().toIso8601String(), 'host': _host ?? rbHosts.first, 'superRelays': _superRelays.length, 'hedyRelays': _hedyRelays.length, 'endpoints': ['GET /matches','GET /matches/live','GET /matches/upcoming','GET /matches/ended','GET /matches/:id','GET /matches/:id/feeds','GET /matches/:id/streams','GET /matches/:id/detail','GET /matches/:id/events','GET /matches/:id/statistic','GET /matches/:id/trend','GET /matches/:id/lineup','GET /matches/:id/analysis','GET /matches/:id/count','GET /matches/:id/odds','GET /matches/:id/<info>','GET /matches/:id/info/<name>','GET /relay/super/:matchId/:streamId/index.m3u8','GET /relay/hedy/:matchId/:streamId/index.m3u8']}); }

    // debug: raw api/match/live list fields — used to discover flags (streaming/operability)
    if (path == '/debug/listfields') { final sportType = int.tryParse(q['sportType'] ?? '') ?? 1; final want = <int>{}; if (q['matchIds'] != null) { for (final p in q['matchIds']!.split(',')) { final v = int.tryParse(p.trim()); if (v != null) want.add(v); } }
      final up = await _get('/sfverx/api/match/live?language=$rbLanguage&sportType=$sportType&stream=true'); if (up == null) return sendError(res, 'unreachable', 502);
      final env = RbEnvelope.decode(up.body); if (!env.ok) return sendError(res, 'envelope ${env.code}: ${env.message}');
      final out = <Map<String, dynamic>>[];
      try { for (final block in pbMessages(pbDecode(env.data), 1)) { final id = pbInt(block, 1); if (id == null) continue; if (want.isNotEmpty && !want.contains(id)) continue;
          out.add({'matchId': id, 'fields': [for (final f in block) {'f': f.number, 'w': f.wireType, if (f.wireType == 0) 'v': f.value, if (f.wireType == 2) 'b': utf8.decode(f.value as Uint8List, allowMalformed: true)}]}); } } on PbFormatException catch (e) { return sendError(res, '$e', 500); }
      return sendJson(res, {'sportType': sportType, 'items': out}); }

    // match list
    if ((path == '/matches' || path == '/matches/live' || path == '/matches/list' || path == '/matches/upcoming' || path == '/matches/ended') && segs.length <= 2) { final sportTypes = <int>{}; if (q['sportTypes'] != null) { for (final p in q['sportTypes']!.split(',')) { final v = int.tryParse(p.trim()); if (v != null) sportTypes.add(v); } } if (q['sportType'] != null) { final v = int.tryParse(q['sportType']!); if (v != null) sportTypes.add(v); } if (sportTypes.isEmpty) sportTypes.addAll(const [1, 2, 7, 14]);
      final lists = await Future.wait(sportTypes.map(_matchesForType)); final seen = <int>{}; final matches = <RbMatch>[]; for (final list in lists) { for (final m in list) { if (seen.add(m.id)) matches.add(m); } }
      final routeLive = path == '/matches/live'; final routeUpcoming = path == '/matches/upcoming'; final routeEnded = path == '/matches/ended';
      final separate = q['separate'] == 'true' || q['split'] == 'true';
      final startedOnly = q['startedOnly'] == 'true' || q['liveOnly'] == 'true' || routeLive; final withFeedsOnly = q['withFeedsOnly'] == 'true';
      final liveOnly = q['liveOnly'] == 'true' || routeLive; final upcomingOnly = q['upcomingOnly'] == 'true' || routeUpcoming;
      // finished (PBMatchStatus >= MS_FINISH) matches are hidden unless asked for —
      // same rule RB's own HomeViewModel.filterData applies to api/match/live.
      // separate=true implies includeEnded so the 'ended' bucket is populated.
      final endedOnly = q['endedOnly'] == 'true' || routeEnded;
      final includeEnded = endedOnly || (q['includeEnded'] == 'true') || (separate && q['includeEnded'] != 'false');
      final search = q['search']?.toLowerCase(); final leagueF = q['league']?.toLowerCase(); final countryF = q['country']?.toLowerCase(); final sportF = int.tryParse(q['sportType'] ?? '');
      // resolve ambiguous matches: started but RB still reports MS_COMING(0).
      // Their streams get pulled at FT, so an empty feed list ⇒ over (see _staleEnded).
      final stale = matches.where((m) => m.started && !m.finished && !m.inPlay).take(40).toList();
      final staleEnded = <int, bool>{};
      if (stale.isNotEmpty && q['resolveStale'] != 'false') { final flags = await Future.wait(stale.map(_staleEnded)); for (var i = 0; i < stale.length; i++) staleEnded[stale[i].id] = flags[i]; }
      bool isEnded(RbMatch m) => m.finished || staleEnded[m.id] == true;
      String phaseOf(RbMatch m) => isEnded(m) ? 'ended' : (m.started ? 'live' : 'upcoming');
      var filtered = matches.where((m) {
        if (isEnded(m) ? !includeEnded : endedOnly) return false;            // bucket: ended vs the rest
        if (startedOnly && !m.started) return false;
        if (withFeedsOnly && (m.noFeeds || staleEnded[m.id] == true)) return false;
        if (liveOnly && !(m.started && !isEnded(m))) return false;
        if (upcomingOnly && (m.started || isEnded(m))) return false;
        if (sportF != null && m.sportType != sportF) return false;
        if (search != null && !(m.title.toLowerCase().contains(search) || m.league.toLowerCase().contains(search))) return false;
        if (leagueF != null && !m.league.toLowerCase().contains(leagueF)) return false;
        if (countryF != null && !m.country.toLowerCase().contains(countryF)) return false;
        return true; }).toList();
      int rank(RbMatch m) => isEnded(m) ? 3 : (m.inPlay ? 0 : (m.started ? 1 : 2));   // 0 in-play · 1 started/MS_COMING · 2 upcoming · 3 ended
      filtered.sort((a, b) { final ra = rank(a), rb = rank(b); if (ra != rb) return ra.compareTo(rb); return ra == 3 ? b.startMs.compareTo(a.startMs) : a.startMs.compareTo(b.startMs); });
      final limit = int.tryParse(q['limit'] ?? ''); if (limit != null && filtered.length > limit) filtered = filtered.sublist(0, limit);
      final list = <Map<String, dynamic>>[]; for (final m in filtered) { final j = matchJson(m); j['phase'] = phaseOf(m); if (staleEnded[m.id] == true) j['staleResolved'] = true; list.add(j); }
      if (separate) {
        final live = list.where((m) => m['phase'] == 'live').toList(); final upcoming = list.where((m) => m['phase'] == 'upcoming').toList(); final ended = list.where((m) => m['phase'] == 'ended').toList();
        return sendJson(res, {'count': list.length, 'liveCount': live.length, 'upcomingCount': upcoming.length, 'endedCount': ended.length, 'live': live, 'upcoming': upcoming, 'ended': ended, 'matches': list}); }
      return sendJson(res, {'count': list.length, 'matches': list}); }

    // per match
    if (segs.isNotEmpty && segs[0] == 'matches' && segs.length >= 2) { final matchIdStr = segs[1]; final matchId = int.tryParse(matchIdStr); if (matchId == null) return sendError(res, 'matchId must be integer'); final sportType = int.tryParse(q['sportType'] ?? '') ?? 1; final relayBase = _base(req, q['relayBase']);

      if (segs.length == 3 && (segs[2] == 'streams' || segs[2] == 'feeds')) { final maxFeeds = int.tryParse(q['maxFeeds'] ?? '') ?? 50; final probe = q['probe'] == 'true'; final feeds = await matchFeeds(matchId, sportType, relayBase, maxFeeds: maxFeeds, probe: probe); final byKind = <String, List<Map<String, dynamic>>>{}; for (final f in feeds) { (byKind[f['kind'] as String? ?? 'other'] ??= []).add(f); } return sendJson(res, {'matchId': matchId, 'sportType': sportType, 'count': feeds.length, 'counts': {for (final k in byKind.keys) k: byKind[k]!.length}, 'superCount': byKind['super']?.length ?? 0, 'hedyCount': byKind['hedy']?.length ?? 0, 'hlsCount': byKind['hls']?.length ?? 0, 'super': byKind['super'] ?? [], 'hedy': byKind['hedy'] ?? [], 'hls': byKind['hls'] ?? [], 'feeds': feeds, if (segs[2] == 'streams') 'streams': feeds.where((f) => f['relayUrl'] != null || f['playableDirectly'] == true).toList()}); }

      if (segs.length == 3 && segs[2] == 'score') { final sc = await matchScore(matchId, sportType); final knownD = await _knownMatch(matchId, sportType); return sendJson(res, {...sc, if (knownD != null) 'match': matchJson(knownD)}); }

      if (segs.length == 4 && segs[2] == 'info') return _matchInfo(res, matchId, sportType, segs[3], q, matchIdStr);
      if (segs.length == 3 && infoApis.containsKey(segs[2])) return _matchInfo(res, matchId, sportType, segs[2], q, matchIdStr);
      if (segs.length == 3 && (segs[2] == 'events' || segs[2] == 'event')) return _matchInfo(res, matchId, sportType, 'event', q, matchIdStr);
      if (segs.length == 3 && (segs[2] == 'statistic' || segs[2] == 'statistics' || segs[2] == 'stats')) return _matchInfo(res, matchId, sportType, 'statistic', q, matchIdStr);

      if (segs.length == 3 && segs[2] == 'detail') { final knownD = await _knownMatch(matchId, sportType); return sendJson(res, {'matchId': matchId, 'sportType': sportType, 'match': knownD == null ? null : matchJson(knownD), 'raw': await apiRaw('/api/match/detail', {'matchId': matchIdStr, 'sportType': '$sportType', 'language': rbLanguage, 'stream': 'true'})}); }

      if (segs.length == 2 || segs.length == 3 && segs[2] == 'match') { RbMatch? known = await _knownMatch(matchId, sportType); final rawDetail = q['includeDetail'] == 'true' ? await apiRaw('/api/match/detail', {'matchId': matchIdStr, 'sportType': '$sportType', 'language': rbLanguage, 'stream': 'true'}) : null; final feeds = q['includeStreams'] == 'true' ? await matchFeeds(matchId, sportType, relayBase) : null; return sendJson(res, {'matchId': matchId, 'sportType': sportType, 'match': known == null ? null : matchJson(known), if (rawDetail != null) 'detailRaw': rawDetail, if (feeds != null) 'feeds': feeds}); }
      return sendError(res, 'unknown match route: $path', 404); }

    // relays
    if (segs.isNotEmpty && segs[0] == 'relay') { final kind = segs.length > 1 ? segs[1] : ''; final relayBase = _base(req, q['relayBase']);

      // /relay/super/:matchId/:streamId/index.m3u8
      if (kind == 'super' && segs.length == 5 && segs[4] == 'index.m3u8') { final matchIdStr = segs[2]; final streamIdStr = segs[3]; final matchId = int.tryParse(matchIdStr) ?? 0; final streamId = int.tryParse(streamIdStr) ?? 0; final sportType = int.tryParse(q['sportType'] ?? '') ?? 1; final key = 'super-$matchIdStr-$streamIdStr'; var relay = _superRelays[key];
        if (relay == null) { final feeds = await _feedsFor(matchId, sportType); final feed = feeds.where((f) => f.id == streamId).firstOrNull; if (feed != null) { final r = await _resolveOne(matchId, sportType, feed); if (r != null && r.kind == 'super') { final p = _superPathOf(r.url); if (p != null) { relay = SuperRelay(key: key, matchId: matchId, streamId: streamId, sportType: sportType, feedPath: p, session: r.session, siteType: r.siteType); _superRelays[key] = relay; } } } }
        if (relay == null) return sendError(res, 'no super relay', 404); final pl = await relay.servePlaylist(relayBase); if (pl == null) return sendError(res, 'upstream failed', 502); return sendHls(res, pl); }

      // /relay/super-seg/:matchId/:streamId/:n
      if (kind == 'super-seg' && segs.length == 5) { final relay = _superRelays['super-${segs[2]}-${segs[3]}']; if (relay == null) return sendError(res, 'no relay', 404); final id = int.tryParse(segs[4]) ?? -1; final up = await relay.fetchSegment(id, range: req.headers.value(HttpHeaders.rangeHeader)); final ct = up?.headers['content-type'] ?? 'video/mp2t'; return _proxyBody(res, up, ct); }

      // /relay/hedy/:matchId/:streamId/index.m3u8
      if (kind == 'hedy' && segs.length == 5 && segs[4] == 'index.m3u8') { final matchId = int.tryParse(segs[2]) ?? 0; final streamId = int.tryParse(segs[3]) ?? 0; final sportType = int.tryParse(q['sportType'] ?? '') ?? 1; final key = 'hedy-$matchId-$streamId'; final relay = _hedyRelays.putIfAbsent(key, () => HedyRelay(key: key, matchId: matchId, streamId: streamId, sportType: sportType)); final pl = await relay.servePlaylist(relayBase); if (pl == null) return sendError(res, 'upstream failed', 502); return sendHls(res, pl); }

      // /relay/hedy-seg/:matchId/:streamId?u=…
      if (kind == 'hedy-seg' && segs.length == 4) { final u = q['u'] ?? ''; final up = await _fetchRaw(u, headers: {'user-agent': hlsUserAgent, 'referer': playerReferer}); return _proxyBody(res, up, 'video/mp2t'); }

      return sendError(res, 'unknown relay route: $path', 404); }

    return sendError(res, 'not found: $path', 404);
  } catch (e, st) { stderr.writeln('[err] $path $e\n$st'); return sendError(res, 'server error: $e', 500); } }

Future<RbMatch?> _knownMatch(int matchId, int sportType) async { final list = await _matchesForType(sportType); for (final m in list) { if (m.id == matchId) return m; } return null; }

Future<void> main(List<String> argv) async { var port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8787; var host = '0.0.0.0'; for (var i = 0; i < argv.length; i++) { if (argv[i] == '--port' && i + 1 < argv.length) port = int.parse(argv[++i]); if (argv[i] == '--host' && i + 1 < argv.length) host = argv[++i]; } final server = await HttpServer.bind(host, port); print('[rb-api] http://$host:$port/health  match info + /super/ + /hedy/ relays'); await for (final req in server) { unawaited(_handle(req)); } }
