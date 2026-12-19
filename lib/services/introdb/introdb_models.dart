/// Pure models for TheIntroDB API v4 (`https://api.theintrodb.org/v4/media`).
///
/// TheIntroDB returns crowdsourced timestamp boundaries (`start_ms`, `end_ms`)
/// for four segment categories: `recap`, `intro`, `credits`, and `preview`.
///
/// Boundary semantics per `https://theintrodb.org/openapi.yaml`:
/// * `start_ms == null`: the segment starts at the beginning of the media (`0 ms`).
/// * `end_ms == null`: the segment runs until the end of the media (`durationMs`).
library;

/// The four segment categories returned by TheIntroDB API v4.
enum SegmentType {
  recap('recap', 'Skip Recap'),
  intro('intro', 'Skip Intro'),
  credits('credits', 'Skip Credits'),
  preview('preview', 'Skip Preview');

  const SegmentType(this.jsonKey, this.buttonLabel);

  final String jsonKey;
  final String buttonLabel;
}

/// How the player handles a given [SegmentType] when the playhead enters it.
enum SkipBehavior {
  /// Show the floating skip pill (`Prompt` — default).
  prompt('Prompt'),

  /// Seek past the segment automatically (`Auto`).
  auto('Auto'),

  /// Ignore this segment category (`Off`).
  off('Off');

  const SkipBehavior(this.label);

  final String label;

  static SkipBehavior parse(String? raw) => switch (raw?.toLowerCase()) {
        'auto' => SkipBehavior.auto,
        'off' => SkipBehavior.off,
        _ => SkipBehavior.prompt,
      };
}

/// A single timestamp interval (`start_ms` .. `end_ms`) for a [SegmentType].
class SkipSegment {
  const SkipSegment({
    required this.type,
    required this.rawStartMs,
    required this.rawEndMs,
  });

  final SegmentType type;

  /// Null in TheIntroDB means `0` (starts at the very beginning of the file).
  final int? rawStartMs;

  /// Null in TheIntroDB means "runs through the end of the file".
  final int? rawEndMs;

  /// Effective start in milliseconds (`0` when [rawStartMs] is null or negative).
  int get effectiveStartMs =>
      (rawStartMs == null || rawStartMs! < 0) ? 0 : rawStartMs!;

  /// Effective end in milliseconds, resolved against the media's [durationMs].
  /// Returns null when both [rawEndMs] is null and [durationMs] is unknown (`<= 0`).
  int? effectiveEndMs(int durationMs) {
    if (rawEndMs != null && rawEndMs! > 0) {
      if (durationMs > 0 && rawEndMs! > durationMs) return durationMs;
      return rawEndMs;
    }
    return durationMs > 0 ? durationMs : null;
  }

  /// True when this segment runs to the end of the file (or within [tailWindowMs]
  /// of [durationMs]), used to decide whether skipping `credits` on a TV episode
  /// should advance to the next episode instead of seeking to EOF.
  bool reachesEndOfMedia(int durationMs, {int tailWindowMs = 5000}) {
    if (rawEndMs == null) return true;
    if (durationMs <= 0) return false;
    return rawEndMs! >= durationMs - tailWindowMs;
  }

  /// Tail guard in milliseconds so seeking to `effectiveEndMs` does not
  /// immediately re-match the segment on the same frame.
  static const int kTailGuardMs = 500;

  /// Whether [positionMs] lies inside this segment's active window.
  bool contains(int positionMs, int durationMs) {
    if (positionMs < 0) return false;
    final start = effectiveStartMs;
    final end = effectiveEndMs(durationMs);
    if (positionMs < start) return false;
    if (end == null) {
      // Open-ended segment (e.g. credits with end_ms: null) before duration is known:
      // only match if start > 0 and we have passed start.
      return start > 0 && positionMs >= start;
    }
    if (end <= start + kTailGuardMs) return false;
    return positionMs >= start && positionMs < (end - kTailGuardMs);
  }

  factory SkipSegment.fromJson(SegmentType type, Map<String, dynamic> json) {
    int? parseMs(dynamic v) {
      if (v == null) return null;
      if (v is int) return v;
      if (v is num) return v.round();
      return int.tryParse('$v');
    }

    return SkipSegment(
      type: type,
      rawStartMs: parseMs(json['start_ms'] ?? json['startMs']),
      rawEndMs: parseMs(json['end_ms'] ?? json['endMs']),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SkipSegment &&
      other.type == type &&
      other.rawStartMs == rawStartMs &&
      other.rawEndMs == rawEndMs;

  @override
  int get hashCode => Object.hash(type, rawStartMs, rawEndMs);

  @override
  String toString() =>
      'SkipSegment(${type.jsonKey}: ${rawStartMs ?? 0}ms..${rawEndMs?.toString() ?? 'EOF'}ms)';
}

/// Grouped segments for a single movie or TV episode from `GET /v4/media`.
class MediaSegments {
  const MediaSegments({
    this.tvdbId,
    this.tmdbId,
    this.mapping,
    this.recap = const [],
    this.intro = const [],
    this.credits = const [],
    this.preview = const [],
  });

  static const empty = MediaSegments();

  final int? tvdbId;
  final int? tmdbId;
  final String? mapping;
  final List<SkipSegment> recap;
  final List<SkipSegment> intro;
  final List<SkipSegment> credits;
  final List<SkipSegment> preview;

  bool get isEmpty =>
      recap.isEmpty && intro.isEmpty && credits.isEmpty && preview.isEmpty;

  bool get isNotEmpty => !isEmpty;

  /// All segments in chronological priority order: recap, intro, credits, preview.
  List<SkipSegment> get all => [
        ...recap,
        ...intro,
        ...credits,
        ...preview,
      ];

  List<SkipSegment> forType(SegmentType type) => switch (type) {
        SegmentType.recap => recap,
        SegmentType.intro => intro,
        SegmentType.credits => credits,
        SegmentType.preview => preview,
      };

  /// Parses a v4 `MediaRecord` JSON payload.
  ///
  /// Handles both flat payloads and wrapped `{ "data": { ... } }` envelopes,
  /// and ignores non-media discriminated union kinds (`versions`, `episodes`).
  factory MediaSegments.fromJson(Map<String, dynamic> json) {
    final root = json['data'] is Map<String, dynamic>
        ? json['data'] as Map<String, dynamic>
        : json;

    final kind = root['kind']?.toString();
    if (kind != null && kind != 'media') {
      return MediaSegments.empty;
    }

    List<SkipSegment> parseList(SegmentType type) {
      final raw = root[type.jsonKey];
      if (raw is List) {
        final out = <SkipSegment>[];
        for (final item in raw) {
          if (item is Map) {
            final seg = SkipSegment.fromJson(
              type,
              Map<String, dynamic>.from(item),
            );
            // Reject degenerate segments where both start and end are null or end <= start.
            if (seg.rawStartMs == null && seg.rawEndMs == null) continue;
            if (seg.rawEndMs != null &&
                seg.rawEndMs! <= seg.effectiveStartMs) {
              continue;
            }
            out.add(seg);
          }
        }
        return out;
      }
      if (raw is Map) {
        final seg = SkipSegment.fromJson(
          type,
          Map<String, dynamic>.from(raw),
        );
        if (seg.rawStartMs == null && seg.rawEndMs == null) return const [];
        if (seg.rawEndMs != null && seg.rawEndMs! <= seg.effectiveStartMs) {
          return const [];
        }
        return [seg];
      }
      return const [];
    }

    int? parseInt(dynamic v) =>
        v is int ? v : (v is num ? v.toInt() : int.tryParse('$v'));

    return MediaSegments(
      tvdbId: parseInt(root['tvdb_id'] ?? root['tvdbId']),
      tmdbId: parseInt(root['tmdb_id'] ?? root['tmdbId']),
      mapping: root['mapping']?.toString(),
      recap: parseList(SegmentType.recap),
      intro: parseList(SegmentType.intro),
      credits: parseList(SegmentType.credits),
      preview: parseList(SegmentType.preview),
    );
  }
}
