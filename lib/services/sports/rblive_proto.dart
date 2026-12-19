/// Minimal protobuf wire reader + typed bindings for the RB Live API.
///
/// There is no `.proto` for this API — the field numbers were recovered from
/// the APK and then re-verified against live responses (see
/// `test/fixtures/rblive_*.bin`). A generated-schema path would add
/// `build_runner` and ~2 000 generated lines for the ~15 fields actually read,
/// so this file does the wire work itself and keeps every field number in one
/// place.
///
/// Decoding is deliberately tolerant: an unknown field is skipped by its wire
/// type, and a malformed payload surfaces as `null` from the typed constructors
/// instead of an exception reaching the UI. A provider that adds fields must not
/// be able to blank the sports screen.
library;

import 'dart:convert';
import 'dart:typed_data';

class PbField {
  const PbField(this.number, this.wireType, this.value);

  /// Field number from the wire key.
  final int number;

  /// 0 = varint, 1 = fixed64, 2 = length-delimited, 5 = fixed32.
  final int wireType;

  /// `int` for varint/fixed fields, `Uint8List` for length-delimited.
  final Object value;

  @override
  String toString() => 'PbField($number, wt$wireType)';
}

class PbFormatException implements Exception {
  const PbFormatException(this.message);
  final String message;
  @override
  String toString() => 'PbFormatException: $message';
}

int _varint(Uint8List b, int i) {
  var result = 0;
  var shift = 0;
  while (true) {
    if (i >= b.length) throw const PbFormatException('truncated varint');
    final byte = b[i++];
    result |= (byte & 0x7F) << shift;
    if (byte & 0x80 == 0) return result;
    shift += 7;
    if (shift > 63) throw const PbFormatException('varint too long');
  }
}

/// Decode one message level into its fields, preserving wire order.
List<PbField> pbDecode(Uint8List bytes) {
  final out = <PbField>[];
  var i = 0;
  while (i < bytes.length) {
    final key = _varint(bytes, i);
    i += _varintLength(bytes, i);
    final number = key >> 3;
    final wire = key & 7;
    switch (wire) {
      case 0:
        final start = i;
        final value = _varint(bytes, i);
        i += _varintLength(bytes, start);
        out.add(PbField(number, wire, value));
      case 1:
        if (i + 8 > bytes.length) throw const PbFormatException('truncated fixed64');
        out.add(PbField(number, wire, bytes.sublist(i, i + 8)));
        i += 8;
      case 2:
        final len = _varint(bytes, i);
        i += _varintLength(bytes, i);
        if (i + len > bytes.length) throw const PbFormatException('truncated bytes');
        out.add(PbField(number, wire, bytes.sublist(i, i + len)));
        i += len;
      case 5:
        if (i + 4 > bytes.length) throw const PbFormatException('truncated fixed32');
        out.add(PbField(number, wire, bytes.sublist(i, i + 4)));
        i += 4;
      default:
        throw PbFormatException('unsupported wire type $wire');
    }
  }
  return out;
}

int _varintLength(Uint8List b, int start) {
  var i = start;
  while (i < b.length && (b[i] & 0x80) != 0) {
    i++;
  }
  return i - start + 1;
}

// ── typed accessors ──────────────────────────────────────────────────────────

int? pbInt(List<PbField> fields, int number) {
  for (final f in fields.reversed) {
    if (f.number == number && f.wireType == 0) return f.value as int;
  }
  return null;
}

String? pbString(List<PbField> fields, int number) {
  for (final f in fields.reversed) {
    if (f.number == number && f.wireType == 2) {
      try {
        return utf8.decode(f.value as Uint8List);
      } catch (_) {
        return null;
      }
    }
  }
  return null;
}

Uint8List? pbBytes(List<PbField> fields, int number) {
  for (final f in fields.reversed) {
    if (f.number == number && f.wireType == 2) return f.value as Uint8List;
  }
  return null;
}

/// All length-delimited occurrences of [number], decoded as nested messages.
/// Malformed entries are dropped rather than propagated.
List<List<PbField>> pbMessages(List<PbField> fields, int number) {
  final out = <List<PbField>>[];
  for (final f in fields) {
    if (f.number != number || f.wireType != 2) continue;
    try {
      out.add(pbDecode(f.value as Uint8List));
    } on PbFormatException {
      // A nested field we cannot read is not worth failing the whole match for.
    }
  }
  return out;
}

List<PbField>? pbMessage(List<PbField> fields, int number) {
  final all = pbMessages(fields, number);
  return all.isEmpty ? null : all.last;
}

// ── envelope ─────────────────────────────────────────────────────────────────

/// `PBResponse` — every endpoint answers with this envelope.
class RbEnvelope {
  RbEnvelope({this.code, this.message = '', Uint8List? data})
      : data = data ?? Uint8List(0);

  final int? code;
  final String message;
  final Uint8List data;

  bool get ok => code == null || code == 0 || code == 200;

  static RbEnvelope decode(Uint8List bytes) {
    try {
      final fields = pbDecode(bytes);
      return RbEnvelope(
        code: pbInt(fields, 2),
        message: pbString(fields, 3) ?? '',
        data: pbBytes(fields, 10) ?? Uint8List(0),
      );
    } on PbFormatException {
      return RbEnvelope(code: -1, message: 'unparseable response');
    }
  }
}

// ── match list ───────────────────────────────────────────────────────────────

/// One fixture from `/sfverx/api/match/live`.
///
/// Field map (verified live):
///   1 matchId · 2 sportType · 3 startTime(ms) · 4 status (10000 = no feeds)
///   10 league { 3.name, 4 logo, 80 country { 3.name, 4.f7 flag } }
///   30 title ("Home vs Away")  ·  30 { 10 { 1 id, 3.name, 4 logo } } per team
class RbMatch {
  const RbMatch({
    required this.id,
    required this.sportType,
    required this.startMs,
    required this.title,
    this.status,
    this.league = '',
    this.leagueLogo = '',
    this.country = '',
    this.homeName = '',
    this.awayName = '',
    this.homeLogo = '',
    this.awayLogo = '',
  });

  final int id;
  final int sportType;
  final int startMs;
  final String title;
  final int? status;
  final String league;
  final String leagueLogo;
  final String country;
  final String homeName;
  final String awayName;
  final String homeLogo;
  final String awayLogo;

  /// The provider sends `status = 10000` for fixtures that have no feeds yet.
  /// Absent means "feeds may exist" (they appear at kickoff).
  bool get noFeeds => status == 10000;

  DateTime get startAt => DateTime.fromMillisecondsSinceEpoch(startMs);

  bool get started => DateTime.now().millisecondsSinceEpoch >= startMs;

  static RbMatch? fromBytes(Uint8List bytes) {
    try {
      return fromFields(pbDecode(bytes));
    } on PbFormatException {
      return null;
    }
  }

  static RbMatch? fromFields(List<PbField> f) {
    final id = pbInt(f, 1);
    if (id == null) return null;
    final sportType = pbInt(f, 2) ?? 0;
    final startMs = pbInt(f, 3) ?? 0;

    var league = '';
    var leagueLogo = '';
    var country = '';
    final leagueMsg = pbMessage(f, 10);
    if (leagueMsg != null) {
      league = _nestedName(leagueMsg, 3) ?? '';
      leagueLogo = normalizeLogo(pbString(leagueMsg, 4) ?? '');
      final countryMsg = pbMessage(leagueMsg, 80);
      if (countryMsg != null) {
        country = _nestedName(countryMsg, 3) ?? '';
      }
    }

    var title = '';
    final teams = <_RbTeam>[];
    for (final block in pbMessages(f, 30)) {
      final inline = pbString(block, 2);
      if (inline != null && inline.trim().isNotEmpty) {
        title = inline.trim();
        continue;
      }
      final teamMsg = pbMessage(block, 10);
      if (teamMsg != null) {
        final team = _RbTeam.fromFields(teamMsg);
        if (team != null) teams.add(team);
      }
    }
    if (title.isEmpty && teams.length >= 2) {
      title = '${teams[0].name} vs ${teams[1].name}';
    }
    if (title.isEmpty) return null;

    return RbMatch(
      id: id,
      sportType: sportType,
      startMs: startMs,
      title: title,
      status: pbInt(f, 4),
      league: league,
      leagueLogo: leagueLogo,
      country: country,
      homeName: teams.isNotEmpty ? teams[0].name : '',
      awayName: teams.length > 1 ? teams[1].name : '',
      homeLogo: teams.isNotEmpty ? teams[0].logo : '',
      awayLogo: teams.length > 1 ? teams[1].logo : '',
    );
  }

  static String? _nestedName(List<PbField> parent, int number) {
    final msg = pbMessage(parent, number);
    return msg == null ? null : pbString(msg, 2);
  }
}

class _RbTeam {
  const _RbTeam({required this.name, required this.logo});
  final String name;
  final String logo;

  static _RbTeam? fromFields(List<PbField> f) {
    final nameMsg = pbMessage(f, 3);
    final name = nameMsg == null ? '' : (pbString(nameMsg, 2) ?? '');
    if (name.isEmpty) return null;

    // Logo is either a whole URL string, or { 7: prefix, 12: file name }.
    var logo = pbString(f, 4) ?? '';
    if (logo.isEmpty) {
      final logoMsg = pbMessage(f, 4);
      if (logoMsg != null) {
        final prefix = pbString(logoMsg, 7) ?? '';
        final file = pbString(logoMsg, 12) ?? '';
        if (prefix.isNotEmpty && file.isNotEmpty) logo = '$prefix$file';
      }
    }
    return _RbTeam(name: name, logo: normalizeLogo(logo));
  }
}

/// The API mixes absolute URLs and "/host/path" forms across logo fields.
String normalizeLogo(String raw) {
  var s = raw.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('//')) return 'https:$s';
  if (s.startsWith('/')) s = s.substring(1);
  if (s.startsWith('http')) return s;
  return 'https://$s';
}

// ── streams ──────────────────────────────────────────────────────────────────

/// A feed reference from `/sfverx/api/match/detail` (`data.2`).
///
/// `url` (field 4) is empty in this response — the address only arrives from
/// `/api/stream/detail` — but it is parsed anyway in case the provider starts
/// filling it in.
class RbStream {
  const RbStream({
    required this.id,
    required this.name,
    required this.siteType,
    this.matchId = 0,
    this.cipherUrl = '',
  });

  final int id;
  final String name;
  final int siteType;
  final int matchId;
  final String cipherUrl;

  static RbStream? fromFields(List<PbField> f) {
    final id = pbInt(f, 1);
    if (id == null) return null;
    return RbStream(
      id: id,
      name: (pbString(f, 3) ?? '').trim(),
      siteType: pbInt(f, 9) ?? 0,
      matchId: pbInt(f, 50) ?? 0,
      cipherUrl: pbString(f, 4) ?? '',
    );
  }

  static List<RbStream> listFromData(Uint8List data) {
    final out = <RbStream>[];
    try {
      for (final block in pbMessages(pbDecode(data), 2)) {
        final s = fromFields(block);
        if (s != null) out.add(s);
      }
    } on PbFormatException {
      return const [];
    }
    return out;
  }
}

/// `/api/stream/detail` — one playable address plus the CDN session header.
class RbStreamDetail {
  const RbStreamDetail({this.stream, this.session = ''});

  final RbStream? stream;

  /// `rb-session` response header. Host-dependent: some CDNs 200 without it,
  /// so it is attached to playback but never required.
  final String session;

  static RbStreamDetail decode(Uint8List body, Map<String, String> headers) {
    var session = '';
    headers.forEach((k, v) {
      if (k.toLowerCase() == 'rb-session') session = v;
    });
    RbStream? stream;
    try {
      final data = RbEnvelope.decode(body).data;
      if (data.isNotEmpty) {
        final blocks = pbMessages(pbDecode(data), 2);
        if (blocks.isNotEmpty) stream = RbStream.fromFields(blocks.first);
      }
    } on PbFormatException {
      stream = null;
    }
    return RbStreamDetail(stream: stream, session: session);
  }
}
