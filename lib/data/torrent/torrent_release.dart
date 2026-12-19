/// One torrent a user can pick, plus the pure parsing and ranking rules that
/// turn the two upstreams' payloads into it.
///
/// Why this layer is pure: the picker's whole value is the ordering. "4K remux,
/// 0 seeders, 29 GB" must not sit above "1080p, 1.2k seeders, 2 GB", and that is
/// a rule, not a network call — so everything here is testable from saved JSON
/// (`test/torrent_release_test.dart`) with no trackers involved.
library;

import '../../core/debrid/release_info.dart';

/// Where a release wants you to sort it.
enum TorrentSort { seeders, sizeAsc, sizeDesc, quality }

const Map<TorrentSort, String> kTorrentSortLabels = {
  TorrentSort.seeders: 'Seeders',
  TorrentSort.sizeAsc: 'Size (small first)',
  TorrentSort.sizeDesc: 'Size (large first)',
  TorrentSort.quality: 'Quality',
};

class TorrentRelease {
  const TorrentRelease({
    required this.title,
    required this.infoHash,
    required this.provider,
    this.fileName,
    this.fileIdx,
    this.seeders,
    this.sizeBytes,
    this.height,
    this.hdr = false,
    this.remux = false,
    this.dolbyVision = false,
    this.magnet,
  });

  /// The release name — this is what tells a CAM from a BluRay, so it is shown
  /// verbatim as the row's subtitle.
  final String title;

  /// Lowercase hex infohash. The stream URL is built from this and [fileIdx].
  final String infoHash;

  /// Tracker or addon the release came from (`1337x`, `Torrentio`, `Knaben`).
  final String provider;

  /// File inside the torrent, when the upstream knows it (Torrentio always
  /// does). Null means the engine has to pick a file after metadata arrives.
  final String? fileName;

  final int? fileIdx;

  /// Live seeders as reported by the upstream. Null when the upstream does not
  /// say — which is not the same as zero, and is not treated as such.
  final int? seeders;

  final int? sizeBytes;
  final int? height;
  final bool hdr;
  final bool remux;
  final bool dolbyVision;

  /// Only set when the upstream hands over a full magnet (Knaben does). For
  /// Torrentio, [magnetUri] builds one from the infohash.
  final String? magnet;

  /// '4K' · '1080p' · '720p' · null when the release states no resolution.
  String? get qualityLabel {
    final h = height;
    if (h == null) return null;
    if (h >= 2160) return '4K';
    return '${h}p';
  }

  String get sizeLabel => sizeBytes == null ? '—' : formatBytes(sizeBytes!);

  bool get isDead => seeders != null && seeders! <= 0;

  /// Identity for "is this the same torrent I played last time" — the infohash
  /// alone spans every file in a pack, so the index has to be part of it.
  String get key => '$infoHash:${fileIdx ?? 0}';

  String get magnetUri => magnet ?? buildMagnet(infoHash, name: title);

  /// The name shown to the user when the upstream gives no release name.
  String get displayTitle =>
      title.trim().isEmpty ? (fileName ?? infoHash) : title.trim();

  Map<String, dynamic> toJson() => {
        'title': title,
        'hash': infoHash,
        'provider': provider,
        if (fileName != null) 'fileName': fileName,
        if (fileIdx != null) 'fileIdx': fileIdx,
        if (seeders != null) 'seeders': seeders,
        if (sizeBytes != null) 'sizeBytes': sizeBytes,
        if (height != null) 'height': height,
        if (hdr) 'hdr': true,
        if (remux) 'remux': true,
        if (dolbyVision) 'dv': true,
        if (magnet != null) 'magnet': magnet,
      };

  factory TorrentRelease.fromJson(Map<String, dynamic> json) => TorrentRelease(
        title: (json['title'] as String?) ?? '',
        infoHash: (json['hash'] as String?) ?? '',
        provider: (json['provider'] as String?) ?? 'Torrent',
        fileName: json['fileName'] as String?,
        fileIdx: (json['fileIdx'] as num?)?.toInt(),
        seeders: (json['seeders'] as num?)?.toInt(),
        sizeBytes: (json['sizeBytes'] as num?)?.toInt(),
        height: (json['height'] as num?)?.toInt(),
        hdr: json['hdr'] == true,
        remux: json['remux'] == true,
        dolbyVision: json['dv'] == true,
        magnet: json['magnet'] as String?,
      );
}

// ── Torrentio (Stremio addon) ───────────────────────────────────────────────

/// One `streams[]` entry of the Torrentio addon response.
///
/// Real payload, verified against the live addon (95 results for one movie):
///
/// ```json
/// { "name": "Torrentio\n4k HDR",
///   "title": "Inception 2010 PROPER Bluray 2160p AV1 HDR10 …-UH [UserHEVC]\n
///             👤 281 💾 8.91 GB ⚙️ 1337x\n🇬🇧 / 🇮🇹",
///   "infoHash": "2849211f…", "fileIdx": 0,
///   "behaviorHints": { "bingeGroup": "torrentio|4k|BluRay|10bit|HDR",
///                      "filename": "Inception.2010…mkv" } }
/// ```
///
/// The numbers live in that emoji-packed `title`, which is why the parsing is
/// here, unit-tested, instead of inside the widget.
TorrentRelease? parseTorrentioStream(Map<String, dynamic> json) {
  final hash = (json['infoHash'] as String?)?.trim().toLowerCase();
  if (hash == null || !_isHexHash(hash)) return null;

  final name = (json['name'] as String?) ?? '';
  final rawTitle = (json['title'] as String?) ?? '';
  final hints = (json['behaviorHints'] as Map?)?.cast<String, dynamic>() ?? const {};

  final lines = rawTitle
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();
  final releaseName = lines.isNotEmpty ? lines.first : '';

  final seeders = _emojiInt(rawTitle, '👤');
  final sizeBytes = _emojiSize(rawTitle);
  final provider = _emojiText(rawTitle, '⚙️') ?? _addonProvider(name);

  // Resolution: the release name states it (`2160p`), otherwise the addon's own
  // `bingeGroup` token does (`…|4k|…`), otherwise the first line of `name`
  // ("Torrentio\n1080p").
  final parsed = ReleaseParser.parse(releaseName.isEmpty ? name : releaseName);
  var height = parsed.height;
  if (height == null) {
    final group = (hints['bingeGroup'] as String?) ?? '';
    height = _heightFromTokens('$group ${name.toLowerCase()}');
  }

  return TorrentRelease(
    title: releaseName.isEmpty ? name : releaseName,
    infoHash: hash,
    provider: provider ?? 'Torrentio',
    fileName: hints['filename'] as String?,
    fileIdx: (json['fileIdx'] as num?)?.toInt(),
    seeders: seeders,
    sizeBytes: sizeBytes,
    height: height,
    hdr: parsed.hdr || rawTitle.toUpperCase().contains('HDR'),
    remux: parsed.remux || releaseName.toUpperCase().contains('REMUX'),
    dolbyVision: parsed.dolbyVision || rawTitle.toUpperCase().contains(' DV'),
  );
}

List<TorrentRelease> parseTorrentioResponse(Map<String, dynamic> json) {
  final streams = json['streams'];
  if (streams is! List) return const [];
  return [
    for (final s in streams)
      if (s is Map) parseTorrentioStream(s.cast<String, dynamic>()),
  ].whereType<TorrentRelease>().toList();
}

// ── Knaben (JSON search API) ────────────────────────────────────────────────

/// One `hits[]` entry of `POST https://api.knaben.org/v1`.
///
/// `{bytes, liveSeeders, seeders, magnetUrl, hash, title, tracker, category…}`
/// — real numbers instead of emoji, and it works when there is no IMDb id.
List<TorrentRelease> parseKnabenHits(
  Map<String, dynamic> json, {
  bool includeXxx = false,
  bool onlyVideo = true,
}) {
  final hits = json['hits'];
  if (hits is! List) return const [];
  final out = <TorrentRelease>[];
  for (final h in hits) {
    if (h is! Map) continue;
    final map = h.cast<String, dynamic>();
    final hash = (map['hash'] as String?)?.trim().toLowerCase();
    if (hash == null || !_isHexHash(hash)) continue;

    final category = ((map['category'] as String?) ?? '').toLowerCase();
    if (!includeXxx && (category.contains('xxx') || category.contains('porn'))) {
      continue;
    }
    // Torrents of games/software/books share the search space; a picker for
    // movies and TV has nothing to do with them.
    if (onlyVideo &&
        !(category.contains('movie') ||
            category.contains('video') ||
            category.contains('tv') ||
            category.contains('series') ||
            category.contains('hd'))) {
      continue;
    }

    final title = ((map['title'] as String?) ?? '').trim();
    final parsed = ReleaseParser.parse(title);
    out.add(TorrentRelease(
      title: title,
      infoHash: hash,
      provider: ((map['tracker'] as String?) ?? 'Knaben').trim(),
      seeders: (map['liveSeeders'] as num?)?.toInt() ??
          (map['seeders'] as num?)?.toInt(),
      sizeBytes: (map['bytes'] as num?)?.toInt(),
      height: parsed.height,
      hdr: parsed.hdr,
      remux: parsed.remux,
      dolbyVision: parsed.dolbyVision,
      magnet: map['magnetUrl'] as String?,
    ));
  }
  return out;
}

// ── ranking / filtering ─────────────────────────────────────────────────────

/// Applies the user's gates. Dead releases are kept: the picker shows them
/// disabled with "0 seeders · may not start", which is more honest than
/// silently pretending a 12-seeder release is the best available.
List<TorrentRelease> applyTorrentFilters(
  List<TorrentRelease> all, {
  int minSeeders = 5,
  int? maxHeight,
  int? maxSizeGb,
}) {
  return [
    for (final r in all)
      if ((r.seeders ?? 0) >= minSeeders)
        if (maxHeight == null || r.height == null || r.height! <= maxHeight)
          if (maxSizeGb == null ||
              r.sizeBytes == null ||
              r.sizeBytes! <= maxSizeGb * 1024 * 1024 * 1024)
            r,
  ];
}

/// Sorts, best first. Ties fall back to seeders then size so the order is
/// stable across rebuilds (a list that reshuffles while you read it is a bug).
List<TorrentRelease> sortReleases(List<TorrentRelease> all, TorrentSort sort) {
  final out = List<TorrentRelease>.from(all);
  int bySeeders(TorrentRelease a, TorrentRelease b) =>
      (b.seeders ?? 0).compareTo(a.seeders ?? 0);
  int bySizeAsc(TorrentRelease a, TorrentRelease b) => (a.sizeBytes ?? 0)
      .compareTo(b.sizeBytes ?? 0);
  switch (sort) {
    case TorrentSort.seeders:
      out.sort((a, b) {
        final c = bySeeders(a, b);
        return c != 0 ? c : bySizeAsc(a, b);
      });
      break;
    case TorrentSort.sizeAsc:
      out.sort((a, b) {
        final c = bySizeAsc(a, b);
        return c != 0 ? c : bySeeders(a, b);
      });
      break;
    case TorrentSort.sizeDesc:
      out.sort((a, b) {
        final c = bySizeAsc(b, a);
        return c != 0 ? c : bySeeders(a, b);
      });
      break;
    case TorrentSort.quality:
      out.sort((a, b) {
        final c = (b.height ?? 0).compareTo(a.height ?? 0);
        if (c != 0) return c;
        // Within a resolution, a remux loses to anything that will actually
        // play on a phone unless it has far more seeders.
        final s = bySeeders(a, b);
        return s != 0 ? s : bySizeAsc(a, b);
      });
      break;
  }
  return out;
}

/// Dedupe by infohash+file, keeping the entry that knows more (a release with a
/// size and seeders beats the same hash from a source that omits them).
List<TorrentRelease> dedupeReleases(Iterable<TorrentRelease> all) {
  final byKey = <String, TorrentRelease>{};
  for (final r in all) {
    final existing = byKey[r.key];
    if (existing == null) {
      byKey[r.key] = r;
      continue;
    }
    final scoreNew = _detailScore(r);
    final scoreOld = _detailScore(existing);
    if (scoreNew > scoreOld) byKey[r.key] = r;
  }
  return byKey.values.toList();
}

int _detailScore(TorrentRelease r) =>
    (r.sizeBytes != null ? 2 : 0) +
    (r.seeders != null ? 2 : 0) +
    (r.height != null ? 1 : 0) +
    (r.fileName != null ? 1 : 0);

// ── small parsers (each one unit tested) ────────────────────────────────────

/// `magnet:?xt=urn:btih:<hash>&dn=<name>` — plus a few public trackers, because
/// a bare infohash with no announce list relies entirely on DHT and is
/// noticeably slower to start in a small swarm.
const List<String> kDefaultTrackers = [
  'udp://tracker.opentrackr.org:1337/announce',
  'udp://open.stealth.si:80/announce',
  'udp://tracker.torrent.eu.org:451/announce',
  'udp://exodus.desync.com:6969/announce',
];

String buildMagnet(String infoHash, {String? name}) {
  final buffer = StringBuffer('magnet:?xt=urn:btih:$infoHash');
  if (name != null && name.trim().isNotEmpty) {
    buffer.write('&dn=${Uri.encodeComponent(name.trim())}');
  }
  for (final t in kDefaultTrackers) {
    buffer.write('&tr=${Uri.encodeComponent(t)}');
  }
  return buffer.toString();
}

final RegExp _hex40 = RegExp(r'^[0-9a-f]{40}$');
bool _isHexHash(String h) => _hex40.hasMatch(h);

/// Reads `👤 281` / `👤 1.2k` out of an emoji field.
int? _emojiInt(String text, String emoji) {
  final i = text.indexOf(emoji);
  if (i < 0) return null;
  final m = RegExp(r'([\d.,]+)\s*([kKmM])?')
      .firstMatch(text.substring(i + emoji.length));
  if (m == null) return null;
  final raw = (m.group(1) ?? '').replaceAll(',', '');
  final value = double.tryParse(raw);
  if (value == null) return null;
  final suffix = (m.group(2) ?? '').toLowerCase();
  final scaled = suffix == 'k' ? value * 1000 : (suffix == 'm' ? value * 1000000 : value);
  return scaled.round();
}

/// Reads `💾 8.91 GB`.
int? _emojiSize(String text) {
  final i = text.indexOf('💾');
  if (i < 0) return null;
  final m = RegExp(r'([\d.,]+)\s*(GB|GiB|MB|MiB|TB|TiB)',
          caseSensitive: false)
      .firstMatch(text.substring(i));
  if (m == null) return null;
  final value = double.tryParse((m.group(1) ?? '').replaceAll(',', ''));
  if (value == null) return null;
  final unit = (m.group(2) ?? '').toUpperCase();
  final multiplier = switch (unit) {
    'TB' || 'TIB' => 1024 * 1024 * 1024 * 1024,
    'GB' || 'GIB' => 1024 * 1024 * 1024,
    'MB' || 'MIB' => 1024 * 1024,
    _ => 1,
  };
  return (value * multiplier).round();
}

/// Reads `⚙️ 1337x` (the provider name) after the emoji.
String? _emojiText(String text, String emoji) {
  final i = text.indexOf(emoji);
  if (i < 0) return null;
  final rest = text.substring(i + emoji.length).trim();
  final first = rest.split(RegExp(r'[\s\n]')).firstWhere(
        (t) => t.trim().isNotEmpty,
        orElse: () => '',
      );
  final cleaned = first.trim();
  return cleaned.isEmpty ? null : cleaned;
}

/// `Torrentio\n4k HDR` → `Torrentio`.
String? _addonProvider(String name) {
  final first = name.split('\n').first.trim();
  return first.isEmpty ? null : first;
}

int? _heightFromTokens(String tokens) {
  final lower = tokens.toLowerCase();
  if (lower.contains('4k') || lower.contains('2160')) return 2160;
  if (lower.contains('1440')) return 1440;
  if (lower.contains('1080')) return 1080;
  if (lower.contains('720')) return 720;
  if (lower.contains('480')) return 480;
  return null;
}

/// `1.85 GB` → `1.85 GB`, `734003200` → `700 MB`. Used by the picker rows.
String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var i = 0;
  while (value >= 1024 && i < suffixes.length - 1) {
    value /= 1024;
    i++;
  }
  final digits = value >= 100 || i == 0 ? 0 : (value >= 10 ? 1 : 2);
  return '${value.toStringAsFixed(digits)} ${suffixes[i]}';
}
