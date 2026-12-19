/// Pure-Dart SRT and WebVTT subtitle parser + binary-search cue lookup.
///
/// Used on Android TV so external subtitles render smoothly in a Flutter overlay
/// layer synced to playback position without ever reloading or interrupting the
/// hardware Media3/ExoPlayer pipeline.
library;

class SubtitleCue {
  const SubtitleCue({
    required this.startMs,
    required this.endMs,
    required this.text,
  });

  final int startMs;
  final int endMs;
  final String text;
}

final RegExp _timestampLinePattern = RegExp(
  r'^\s*(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}\s*-->\s*(\d{1,2}:)?\d{2}:\d{2}[,.]\d{3}',
);

final RegExp _timestampExtractPattern = RegExp(
  r'(?:(\d{1,2}):)?(\d{2}):(\d{2})[,.](\d{3})\s*-->\s*(?:(\d{1,2}):)?(\d{2}):(\d{2})[,.](\d{3})',
);

final RegExp _htmlTagPattern = RegExp(r'<[^>]+>');
final RegExp _assTagPattern = RegExp(r'\{\\[^}]*\}');

int _parseTimestampMs(
  String? hoursStr,
  String minutesStr,
  String secondsStr,
  String millisStr,
) {
  final hours = hoursStr != null ? int.parse(hoursStr) : 0;
  final minutes = int.parse(minutesStr);
  final seconds = int.parse(secondsStr);
  final millis = int.parse(millisStr);
  return ((hours * 3600 + minutes * 60 + seconds) * 1000) + millis;
}

String _cleanCueText(List<String> lines) {
  final cleaned = <String>[];
  for (final rawLine in lines) {
    final stripped = rawLine
        .replaceAll(_assTagPattern, '')
        .replaceAll(_htmlTagPattern, '')
        .trim();
    if (stripped.isNotEmpty) {
      cleaned.add(stripped);
    }
  }
  return cleaned.join('\n');
}

/// Parses SRT or WebVTT text into sorted [SubtitleCue] entries.
List<SubtitleCue> parseSubtitles(String raw) {
  if (raw.isEmpty) return const [];

  var normalized = raw;
  if (normalized.startsWith('\uFEFF')) {
    normalized = normalized.substring(1);
  }
  normalized = normalized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

  final lines = normalized.split('\n');
  final cues = <SubtitleCue>[];

  var i = 0;
  // Skip WebVTT header block if present.
  if (lines.isNotEmpty && lines[0].trim().startsWith('WEBVTT')) {
    i = 1;
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      i++;
    }
  }

  while (i < lines.length) {
    final line = lines[i].trim();
    if (line.isEmpty) {
      i++;
      continue;
    }

    // Skip NOTE / STYLE / REGION blocks in WebVTT.
    if (line.startsWith('NOTE') ||
        line.startsWith('STYLE') ||
        line.startsWith('REGION')) {
      i++;
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        i++;
      }
      continue;
    }

    String? timingLine;
    if (_timestampLinePattern.hasMatch(line)) {
      timingLine = line;
      i++;
    } else if (i + 1 < lines.length &&
        _timestampLinePattern.hasMatch(lines[i + 1].trim())) {
      // Cue index or identifier followed by timing line.
      timingLine = lines[i + 1].trim();
      i += 2;
    } else {
      i++;
      continue;
    }

    final match = _timestampExtractPattern.firstMatch(timingLine);
    if (match == null) {
      while (i < lines.length && lines[i].trim().isNotEmpty) {
        i++;
      }
      continue;
    }

    final startMs = _parseTimestampMs(
      match.group(1),
      match.group(2)!,
      match.group(3)!,
      match.group(4)!,
    );
    final endMs = _parseTimestampMs(
      match.group(5),
      match.group(6)!,
      match.group(7)!,
      match.group(8)!,
    );

    final textLines = <String>[];
    while (i < lines.length && lines[i].trim().isNotEmpty) {
      textLines.add(lines[i]);
      i++;
    }

    final text = _cleanCueText(textLines);
    if (text.isNotEmpty && endMs >= startMs) {
      cues.add(SubtitleCue(startMs: startMs, endMs: endMs, text: text));
    }
  }

  cues.sort((a, b) => a.startMs.compareTo(b.startMs));
  return cues;
}

/// Returns the active subtitle text for [positionMs], or `''` if none match.
String activeSubtitleText(List<SubtitleCue> cues, int positionMs) {
  if (cues.isEmpty || positionMs < 0) return '';

  // Binary search for the rightmost cue with startMs <= positionMs.
  var lo = 0;
  var hi = cues.length - 1;
  var idx = -1;
  while (lo <= hi) {
    final mid = (lo + hi) >> 1;
    if (cues[mid].startMs <= positionMs) {
      idx = mid;
      lo = mid + 1;
    } else {
      hi = mid - 1;
    }
  }

  if (idx < 0) return '';

  // Scan backwards across a small window to catch overlapping cues whose
  // startMs <= cues[idx].startMs <= positionMs <= endMs.
  final active = <String>[];
  final minScan = (idx - 10) < 0 ? 0 : (idx - 10);
  for (var i = minScan; i <= idx; i++) {
    final cue = cues[i];
    if (cue.startMs <= positionMs && positionMs <= cue.endMs) {
      active.add(cue.text);
    }
  }
  return active.join('\n');
}
