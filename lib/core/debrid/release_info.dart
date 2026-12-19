/// Parses resolver release names into structured quality signals, then ranks
/// them so `Auto` picks something a phone can actually play.
///
/// The resolver's own default ordering is *largest first*, so an unfiltered
/// query hands back a 29 GB Remux as result #1. Everything here exists to make
/// that not happen: [RankOptions.maxSizeGb] and [RankOptions.maxHeight] are hard
/// rejections, and [rankCandidates] orders what survives.
///
/// All of it is pure and synchronous — no network, no Flutter — so it is the
/// cheapest thing in this feature to test exhaustively. [releaseInfoParserSpec]
/// at the bottom records the real titles these rules were written against.
library;

import 'resolver_client.dart';

/// Quality signals scraped out of a release name.
class ReleaseInfo {
  const ReleaseInfo({
    this.sizeMb,
    this.height,
    this.codec,
    this.hdr = false,
    this.hdr10Plus = false,
    this.dolbyVision = false,
    this.remux = false,
    this.imax = false,
    this.bitDepth,
    this.audioChannels,
    this.audioFormat,
    this.languages = const [],
    this.source,
    this.proper = false,
    this.repack = false,
    this.releaseGroup,
  });

  /// Normalised to megabytes so size comparisons never mix units.
  final int? sizeMb;

  /// Vertical resolution (2160, 1080, 720 …). Null for releases that state no
  /// resolution at all — REMUXes usually carry none, which is itself a signal
  /// (see [isUnknownQuality]).
  final int? height;

  /// Normalised codec family: `av1`, `hevc`, `h264`, or null.
  final String? codec;

  final bool hdr;
  final bool hdr10Plus;
  final bool dolbyVision;

  /// A bitstream copy of the source disc. Large, and frequently 7.1 TrueHD that
  /// a phone cannot decode.
  final bool remux;

  final bool imax;
  final int? bitDepth;

  final int? audioChannels;

  /// `Atmos`, `TrueHD`, `DTS-HD MA`, `DTS`, `DD+`, `DD`, `AAC`, `FLAC`, â€¦
  final String? audioFormat;

  /// Canonical language names, first-seen order, de-duplicated.
  final List<String> languages;

  /// `Blu-ray`, `WEB-DL`, `WEBRip`, `HDTV`, `DVD`, `HDRip`, `CAM/TS`.
  final String? source;

  final bool proper;
  final bool repack;

  /// The trailing `-GROUP` when there is one.
  final String? releaseGroup;

  bool get isUnknownQuality => height == null;

  double get sizeGb => (sizeMb ?? 0) / 1024.0;

  /// Cinejoy-style section label for a file list.
  String get qualityGroup => switch (height) {
    4320 => '8K UHD',
    2160 => '4K Ultra HD',
    1440 => '1440p QHD',
    1080 => '1080p Full HD',
    720 => '720p HD',
    480 => '480p SD',
    _ => height == null ? 'Other' : '${height}p',
  };

  /// Short label used by the filter chips.
  String get qualityChip => switch (height) {
    4320 || 2160 => '4K',
    1440 => '1440p',
    1080 => '1080p',
    720 => '720p',
    480 => '480p',
    _ => 'Other',
  };

  String? get channelsLabel => switch (audioChannels) {
    10 => '1.0',
    20 => '2.0',
    51 => '5.1',
    71 => '7.1',
    90 => '9.0',
    _ => audioChannels == null ? null : '${audioChannels!}ch',
  };

  String? get audioLabel {
    final format = audioFormat;
    if (format == null) return null;
    final channels = channelsLabel;
    return channels == null ? format : '$format $channels';
  }

  /// Concise, ordered badges for a download row.
  List<String> get tags {
    final out = <String>[];
    if (remux) out.add('REMUX');
    if (source != null && source != 'REMUX') out.add(source!);
    if (hdr10Plus) {
      out.add('HDR10+');
    } else if (hdr) {
      out.add('HDR');
    }
    if (dolbyVision) out.add('DV');
    if (imax) out.add('IMAX');
    if (proper) out.add('PROPER');
    if (repack) out.add('REPACK');

    final codecLabel = switch (codec) {
      'hevc' => 'HEVC',
      'h264' => 'AVC',
      'av1' => 'AV1',
      'vp9' => 'VP9',
      'xvid' => 'XviD',
      'divx' => 'DivX',
      _ => null,
    };
    if (codecLabel != null) out.add(codecLabel);
    if (bitDepth != null) out.add('${bitDepth!}-bit');
    final audio = audioLabel;
    if (audio != null) out.add(audio);
    if (languages.isNotEmpty) out.add(languages.join(', '));
    return out;
  }

  @override
  String toString() =>
      'ReleaseInfo(${sizeGb.toStringAsFixed(1)}GB, '
      '${height ?? "?"}p, ${codec ?? "?"}, hdr:$hdr, dv:$dolbyVision, '
      'remux:$remux, ch:${audioChannels ?? "?"}, src:${source ?? "?"}, '
      'audio:${audioFormat ?? "?"}, langs:${languages.join("/")})';
}

/// Gates and preferences for ranking.
class RankOptions {
  const RankOptions({
    this.maxSizeGb = 12,
    this.maxHeight = 1080,
    this.preferHdr = true,
  });

  final int maxSizeGb;

  /// Ceiling. 2160p HEVC/AV1 software-decodes and stutters under libmpv on
  /// Android, so 1080p is the shipped default.
  final int maxHeight;

  final bool preferHdr;

  int get maxSizeMb => maxSizeGb * 1024;
}

class RankedCandidate {
  const RankedCandidate({
    required this.stream,
    required this.info,
    required this.score,
    this.headers,
    this.rejectReason,
    this.overCeiling = false,
    this.scraperId = '',
  });

  /// Copy with [scraperId] stamped ('' keeps the current value).
  RankedCandidate withScraperId(String id) => id.isEmpty || id == scraperId
      ? this
      : RankedCandidate(
          stream: stream,
          info: info,
          score: score,
          headers: headers,
          rejectReason: rejectReason,
          overCeiling: overCeiling,
          scraperId: id,
        );

  final ResolverStream stream;
  final ReleaseInfo info;

  /// Higher is better. Meaningless when [isRejected].
  final int score;

  /// HTTP headers required for playback (e.g. Referer/Origin).
  final Map<String, String>? headers;

  /// Canonical scraper id that produced this candidate (`cinejoy`,
  /// `cinemaos`, `111477` for resolver rows, '' when unknown). Candidate
  /// lists are ordered by the embed fetch order using this id.
  final String scraperId;

  /// Non-null when the candidate failed a hard gate.
  final String? rejectReason;

  /// Taller than the viewer's ceiling. Still playable if they pick it, but it
  /// sorts last and Auto skips it while anything inside the ceiling exists.
  final bool overCeiling;

  bool get isRejected => rejectReason != null;

  @override
  String toString() =>
      'RankedCandidate(score: $score, '
      '${isRejected ? "REJECTED($rejectReason)" : info.toString()})';
}

class ReleaseParser {
  const ReleaseParser._();

  /// The resolver appends `[<tag> <size>]`, e.g. `[a11 3.9 GB]`. Tolerate any
  /// tag and any unit so a format change upstream degrades to "unknown size"
  /// rather than to zero.
  static final RegExp _size = RegExp(
    r'\[?\s*(\d+(?:[.,]\d+)?)\s*(TB|GB|MB)\s*\]?',
    caseSensitive: false,
  );

  /// The same span, anchored at a trailing bracket group, so it can be excised
  /// before the release name is scanned for quality signals.
  static final RegExp _sizeSuffix = RegExp(
    r'\[[^\]]*\d+(?:[.,]\d+)?\s*(?:TB|GB|MB)[^\]]*\]\s*$',
    caseSensitive: false,
  );

  /// Only accept resolutions in the set real releases use. Without this, `5.1`
  /// audio and `10bit` would both be misread as heights.
  static const Set<int> _knownHeights = {
    240,
    360,
    480,
    540,
    576,
    720,
    1080,
    1440,
    2160,
    4320,
  };

  static final RegExp _height = RegExp(r'(\d{3,4})\s*[pi]\b');
  static final RegExp _codec = RegExp(
    r'\b(x265|x264|h\.?265|h\.?264|hevc|avc|av1|xvid|divx|vp9)\b',
    caseSensitive: false,
  );
  static final RegExp _hdr = RegExp(
    r'\bHDR\s?10\+?\b|\bHDR\b|\bHLG\b',
    caseSensitive: false,
  );
  static final RegExp _hdr10Plus = RegExp(
    r'\bHDR10(?:\+|[\s._-]?PLUS)(?![A-Z0-9])',
    caseSensitive: false,
  );
  static final RegExp _dolbyVision = RegExp(
    r'DOLBY[\s._-]?VISION|\bDV\b|\bDoVi\b',
    caseSensitive: false,
  );
  static final RegExp _remux = RegExp(r'\bREMUX\b', caseSensitive: false);
  static final RegExp _imax = RegExp(r'\bIMAX\b', caseSensitive: false);
  static final RegExp _bitDepth = RegExp(
    r'(?<![\d])(10|12)\s*[-\s]?bit\b',
    caseSensitive: false,
  );
  static final RegExp _proper = RegExp(r'\bPROPER\b', caseSensitive: false);
  static final RegExp _repack = RegExp(r'\bREPACK\b', caseSensitive: false);

  /// Channel layout notation is `N.0`, `N.1`, `N 1` or `N_1` (5.1, 7 1,
  /// 2.0). Anchoring the fractional digit to 0/1 is what keeps this from
  /// matching the `3.9` in a size tag or a `1.5` in a version string.
  static final RegExp _channels = RegExp(r'(?<![\d])(\d)[ ._-]([01])(?![\d])');

  static final RegExp _group = RegExp(r'-([A-Za-z0-9]{2,})\s*(?:\[|$)');

  static final RegExp _webDl = RegExp(
    r'\bWEB[ ._-]?DL\b',
    caseSensitive: false,
  );
  static final RegExp _webRip = RegExp(
    r'\bWEB[ ._-]?RIP\b',
    caseSensitive: false,
  );
  static final RegExp _bluRay = RegExp(
    r'\b(?:BLU[ ._-]?RAY|BDRIP|BRRIP|BDREMUX)\b',
    caseSensitive: false,
  );
  static final RegExp _hdtv = RegExp(r'\bHDTV(?:RIP)?\b', caseSensitive: false);
  static final RegExp _dvd = RegExp(
    r'\b(?:DVDRIP|DVD)\b',
    caseSensitive: false,
  );
  static final RegExp _hdrip = RegExp(r'\bHDRIP\b', caseSensitive: false);
  static final RegExp _cam = RegExp(
    r'\b(?:HDCAM|CAM|HDTS|TS|TELESYNC)\b',
    caseSensitive: false,
  );

  static final RegExp _atmos = RegExp(r'\bATMOS\b', caseSensitive: false);
  static final RegExp _trueHd = RegExp(r'\bTRUEHD\b', caseSensitive: false);
  static final RegExp _dtsHdMa = RegExp(
    r'\bDTS[ ._-]?HD[ ._-]?(?:MA|MASTER)\b',
    caseSensitive: false,
  );
  static final RegExp _dtsHd = RegExp(
    r'\bDTS[ ._-]?HD\b',
    caseSensitive: false,
  );
  static final RegExp _dtsX = RegExp(r'\bDTS[ ._-]?X\b', caseSensitive: false);
  static final RegExp _dts = RegExp(r'\bDTS\b', caseSensitive: false);
  static final RegExp _ddPlus = RegExp(
    r'\bDDP\d?\b|\bDD\+\b|\bEAC3\b|\bE-?AC-?3\b|DOLBY[ ._-]?DIGITAL[ ._-]?PLUS',
    caseSensitive: false,
  );
  static final RegExp _dd = RegExp(
    r'\bDD\b|\bAC3\b|\bAC-?3\b|DOLBY[ ._-]?DIGITAL\b',
    caseSensitive: false,
  );
  static final RegExp _aac = RegExp(r'\bAAC\b', caseSensitive: false);
  static final RegExp _flac = RegExp(r'\bFLAC\b', caseSensitive: false);
  static final RegExp _opus = RegExp(r'\bOPUS\b', caseSensitive: false);

  /// Exact filename tokens that mean a language. Short ambiguous codes such as
  /// `EN`/`HI` are deliberately omitted; release names use `ENG`/`HIN`.
  static const Map<String, String> _languageTokens = {
    'ENG': 'English',
    'ENGLISH': 'English',
    'HIN': 'Hindi',
    'HINDI': 'Hindi',
    'TAM': 'Tamil',
    'TAMIL': 'Tamil',
    'TEL': 'Telugu',
    'TELUGU': 'Telugu',
    'MAL': 'Malayalam',
    'MALAYALAM': 'Malayalam',
    'KAN': 'Kannada',
    'KANNADA': 'Kannada',
    'BEN': 'Bengali',
    'BENGALI': 'Bengali',
    'ITA': 'Italian',
    'ITALIAN': 'Italian',
    'SPA': 'Spanish',
    'SPANISH': 'Spanish',
    'LATINO': 'Spanish',
    'FRE': 'French',
    'FRENCH': 'French',
    'GER': 'German',
    'GERMAN': 'German',
    'JPN': 'Japanese',
    'JAPANESE': 'Japanese',
    'KOR': 'Korean',
    'KOREAN': 'Korean',
    'CHI': 'Chinese',
    'CHINESE': 'Chinese',
    'RUS': 'Russian',
    'RUSSIAN': 'Russian',
    'POR': 'Portuguese',
    'PORTUGUESE': 'Portuguese',
    'ARA': 'Arabic',
    'ARABIC': 'Arabic',
    'TUR': 'Turkish',
    'TURKISH': 'Turkish',
    'DUT': 'Dutch',
    'DUTCH': 'Dutch',
    'POL': 'Polish',
    'POLISH': 'Polish',
    'THA': 'Thai',
    'THAI': 'Thai',
    'IND': 'Indonesian',
    'INDONESIAN': 'Indonesian',
    'VIE': 'Vietnamese',
    'VIETNAMESE': 'Vietnamese',
    'UKR': 'Ukrainian',
    'UKRAINIAN': 'Ukrainian',
    'MULTI': 'Multi',
    'DUAL': 'Dual Audio',
  };

  static ReleaseInfo parse(String title) {
    final text = title.trim();

    int? sizeMb;
    final sizeMatch = _size.firstMatch(text);
    if (sizeMatch != null) {
      final value = double.tryParse(sizeMatch.group(1)!.replaceAll(',', '.'));
      final unit = sizeMatch.group(2)!.toUpperCase();
      if (value != null) {
        sizeMb = switch (unit) {
          'TB' => (value * 1024 * 1024).round(),
          'GB' => (value * 1024).round(),
          _ => value.round(),
        };
      }
    }

    // Everything below reads the *release name*, with the resolver's trailing
    // `[tag size]` suffix removed. Scanning the full string would let the size
    // digits leak into every other field — `3.9 GB` reads as 3.9 channels.
    final name = text.replaceFirst(_sizeSuffix, ' ').trim();

    // `WxH` dimensions: CNO labels its 4K servers `3832x1604` / `3840x2160`.
    // The height is the wrong signal there — a 2.39:1 crop is 1604 tall and
    // still a 4K master — so the width decides the tier.
    final dims = RegExp(r'(\d{3,4})\s*[x\u00d7]\s*(\d{3,4})').firstMatch(name);
    int? dimsHeight;
    if (dims != null) {
      final w = int.tryParse(dims.group(1)!) ?? 0;
      final h = int.tryParse(dims.group(2)!) ?? 0;
      if (w > 0 || h > 0) dimsHeight = qualityTierForDims(w, h);
    }

    int? height;
    for (final m in _height.allMatches(name)) {
      final v = int.tryParse(m.group(1)!);
      if (v != null && _knownHeights.contains(v)) {
        height = v;
        break;
      }
    }
    height ??= dimsHeight;
    if (height == null) {
      final upper = name.toUpperCase();
      if (RegExp(r'\b8K\b').hasMatch(upper)) {
        height = 4320;
      } else if (RegExp(r'\b4K\b|\bUHD\b').hasMatch(upper)) {
        height = 2160;
      } else if (RegExp(r'\bFHD\b').hasMatch(upper)) {
        height = 1080;
      }
    }

    final codecRaw = _codec.firstMatch(name)?.group(1)?.toLowerCase();
    final codec = switch (codecRaw) {
      'x265' || 'h.265' || 'h265' || 'hevc' => 'hevc',
      'x264' || 'h.264' || 'h264' || 'avc' => 'h264',
      'av1' => 'av1',
      _ => codecRaw,
    };

    // A file often lists several tracks (`DDP 5.1 + TrueHD Atmos 7.1`). Keep the
    // richest layout; it is the one the row's primary audio badge refers to.
    int? channels;
    for (final match in _channels.allMatches(name)) {
      final hi = int.tryParse(match.group(1)!);
      final lo = int.tryParse(match.group(2)!);
      if (hi == null || lo == null) continue;
      final value = hi * 10 + lo;
      if (channels == null || value > channels) channels = value;
    }

    final remux = _remux.hasMatch(name);
    String? source;
    if (_webDl.hasMatch(name)) {
      source = 'WEB-DL';
    } else if (_webRip.hasMatch(name)) {
      source = 'WEBRip';
    } else if (_bluRay.hasMatch(name)) {
      source = 'Blu-ray';
    } else if (_hdtv.hasMatch(name)) {
      source = 'HDTV';
    } else if (_dvd.hasMatch(name)) {
      source = 'DVD';
    } else if (_hdrip.hasMatch(name)) {
      source = 'HDRip';
    } else if (_cam.hasMatch(name)) {
      source = 'CAM/TS';
    } else if (remux) {
      source = 'REMUX';
    }

    String? audioFormat;
    if (_atmos.hasMatch(name)) {
      audioFormat = 'Atmos';
    } else if (_trueHd.hasMatch(name)) {
      audioFormat = 'TrueHD';
    } else if (_dtsHdMa.hasMatch(name)) {
      audioFormat = 'DTS-HD MA';
    } else if (_dtsHd.hasMatch(name)) {
      audioFormat = 'DTS-HD';
    } else if (_dtsX.hasMatch(name)) {
      audioFormat = 'DTS:X';
    } else if (_dts.hasMatch(name)) {
      audioFormat = 'DTS';
    } else if (_ddPlus.hasMatch(name)) {
      audioFormat = 'DD+';
    } else if (_dd.hasMatch(name)) {
      audioFormat = 'DD';
    } else if (_aac.hasMatch(name)) {
      audioFormat = 'AAC';
    } else if (_flac.hasMatch(name)) {
      audioFormat = 'FLAC';
    } else if (_opus.hasMatch(name)) {
      audioFormat = 'Opus';
    }

    final languages = <String>[];
    for (final token in name.toUpperCase().split(RegExp(r'[^A-Z0-9]+'))) {
      final language = _languageTokens[token];
      if (language != null && !languages.contains(language)) {
        languages.add(language);
      }
    }

    final bitDepth = int.tryParse(_bitDepth.firstMatch(name)?.group(1) ?? '');

    return ReleaseInfo(
      sizeMb: sizeMb,
      height: height,
      codec: codec,
      hdr: _hdr.hasMatch(name),
      hdr10Plus: _hdr10Plus.hasMatch(name),
      dolbyVision: _dolbyVision.hasMatch(name),
      remux: remux,
      imax: _imax.hasMatch(name),
      bitDepth: bitDepth,
      audioChannels: channels,
      audioFormat: audioFormat,
      languages: List.unmodifiable(languages),
      source: source,
      proper: _proper.hasMatch(name),
      repack: _repack.hasMatch(name),
      releaseGroup: _group.firstMatch(name)?.group(1),
    );
  }
}

/// Quality tier for a raw `WxH` pair.
///
/// CNO labels its servers with dimensions and the set is wide: `3840x2160`
/// (UHD), `3832x1604` (4K letterboxed to 2.39:1), `4096x2160` (DCI), and
/// 1920-wide crops. The **width** decides the tier — a 4K master cropped to
/// 1604 lines is still 4K, and treating its height as 1604p demotes it below
/// 1080p rows that are actually smaller.
int qualityTierForDims(int width, int height) {
  if (width >= 3200 || height >= 2000) return 2160;
  if (width >= 2400 || height >= 1400) return 1440;
  if (width >= 1700 || height >= 1000) return 1080;
  if (width >= 1100 || height >= 700) return 720;
  return 480;
}

/// Apply the hard gates and score what survives.
List<RankedCandidate> rankCandidates(
  List<ResolverStream> streams,
  RankOptions options,
) {
  final ranked = <RankedCandidate>[];

  for (final stream in streams) {
    final info = ReleaseParser.parse(stream.title);

    final size = info.sizeMb;
    if (size != null && size > options.maxSizeMb) {
      ranked.add(
        RankedCandidate(
          stream: stream,
          info: info,
          score: 0,
          rejectReason:
              'too large (${info.sizeGb.toStringAsFixed(1)} GB > '
              '${options.maxSizeGb} GB)',
        ),
      );
      continue;
    }

    final height = info.height;
    // Over the ceiling is a preference, not a rejection: a 4K row is still a
    // row the viewer may want (and CNO only offers some titles at 4K). It sorts
    // last and is never auto-picked while something inside the ceiling exists.
    final overCeiling = height != null && height > options.maxHeight;

    ranked.add(
      RankedCandidate(
        stream: stream,
        info: info,
        score: overCeiling ? 0 : _score(info, options),
        overCeiling: overCeiling,
      ),
    );
  }

  ranked.sort((a, b) {
    // Rejected candidates always sink to the bottom.
    if (a.isRejected != b.isRejected) return a.isRejected ? 1 : -1;
    if (a.score != b.score) return b.score.compareTo(a.score);
    // Tie-break toward the smaller file: same quality should not cost 4x the
    // data on a metered connection.
    return (a.info.sizeMb ?? 1 << 30).compareTo(b.info.sizeMb ?? 1 << 30);
  });

  return ranked;
}

int _score(ReleaseInfo info, RankOptions options) {
  var score = 0;

  // Resolution is the dominant term, scaled so that hitting the ceiling exactly
  // is worth ~1000 and dropping a tier costs proportionally.
  final height = info.height;
  if (height == null) {
    // No stated resolution: almost always a source-bitstream REMUX, so treat it
    // as the weakest thing we will accept rather than the strongest.
    score += 200;
  } else {
    score += 1000 - (options.maxHeight - height).clamp(0, 10000);
  }

  if (options.preferHdr) {
    if (info.hdr) score += 50;
    if (info.dolbyVision) score += 40;
  }

  // Efficient codecs first: same picture, less bandwidth and less decoder work.
  // Deliberately small (5-30 points) so this only decides ties at equal
  // resolution *and* near-equal size — it must not outvote a 2 GB difference,
  // because on a phone the smaller file is the one you can actually watch.
  score += switch (info.codec) {
    'av1' => 30,
    'hevc' => 25,
    'h264' => 10,
    _ => 0,
  };

  if (info.remux) score -= 60;

  // Lossless/lossy-multichannel audio a phone usually cannot decode.
  final ch = info.audioChannels;
  if (ch != null && ch >= 70) score -= 25;

  // Size penalty, ~8 points per GB and floored so a huge file cannot dominate
  // the ordering. At this weight a 1.8 GB gap (3.9 vs 5.7) outweighs the
  // AV1-vs-HEVC codec bonus, which is the behaviour we want on metered data.
  score -= (info.sizeGb.clamp(0, 12) * 8).round();

  return score;
}

/// The real resolver titles these rules were written against (captured live
/// 2026-09 from `st.111477.xyz` for `tmdb:278` and `tmdb:1396:1:1`). Kept as
/// documentation for `release_info_test.dart`; each of the first five is what
/// makes the naive "just take result #1" behaviour unusable.
const List<String> releaseInfoParserSpec = [
  'The.Shawshank.Redemption.1994.1080p.BluRay.DDP.5.1.x265-EDGE2020.mkv-[N-Z-B]-xpost.mkv [a11 3.9 GB]',
  'The.Shawshank.Redemption.1994.Bluray.1080p.AV1.OPUS.5.1-UH.mkv [a11 5.7 GB]',
  'The.Shawshank.Redemption.1994.Remastered.2160p.BluRay.x265.10bit.DTS-WiKi.mkv [a11 26.0 GB]',
  'The Shawshank Redemption (1994) REMUX (AVC DTSHD-MA) - FiNAL.mkv [a11 29.3 GB]',
  'The.Shawshank.Redemption.1994.Hybrid.1080p.BluRay.REMUX.AVC.TrueHD.5.1-EPSiLON.mkv [a11 28.4 GB]',
  'Breaking.Bad.S01E01.(2008).1080p.WEBRIP.HEVC.OPUS2.0.mkv [a11 510.7 MB]',
  'Game of Thrones (2011) - S02E09 - Blackwater [Bluray-2160p Remux][DV HDR10][TrueHD Atmos 7.1][HEVC]-FraMeSToR.mkv [a11 25.0 GB]',
];
