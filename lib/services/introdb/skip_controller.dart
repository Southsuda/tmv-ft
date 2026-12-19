/// Pure decision engine for TheIntroDB skip segments.
///
/// Kept free of Flutter widgets and player state so every edge case (auto-skip
/// loop protection when the user rewinds, credits advancing to the next episode,
/// per-category `Prompt` / `Auto` / `Off` toggles) is deterministic and unit-tested.
library;

import '../../core/play_sources.dart';
import 'introdb_models.dart';

/// What the player should do on the current tick for [segment].
enum SkipActionKind {
  /// Show the floating skip pill (`Skip Intro`, `Skip Recap`, `Next Episode`, etc.).
  showPrompt,

  /// Seek immediately to [SkipDecision.targetMs].
  autoSeek,

  /// Advance immediately to the next episode (when `credits` reaches EOF on a
  /// TV episode with a next episode available and `skipCredits == Auto`).
  autoNextEpisode,
}

class SkipDecision {
  const SkipDecision({
    required this.kind,
    required this.segment,
    this.targetMs,
    this.advancesToNextEpisode = false,
  });

  final SkipActionKind kind;
  final SkipSegment segment;

  /// Where to seek in milliseconds when skipping this segment (null when
  /// [advancesToNextEpisode] is true and there is no seek target).
  final int? targetMs;

  /// True when activating this skip (or auto-skipping it) should advance to the
  /// next TV episode instead of seeking to the end of the file.
  final bool advancesToNextEpisode;

  /// The label shown on the floating pill when [kind] is [SkipActionKind.showPrompt].
  String get label =>
      advancesToNextEpisode ? 'Next Episode' : segment.type.buttonLabel;
}

/// Evaluates the active [SkipDecision] at [positionMs] / [durationMs].
///
/// * [handledSegments]: segments already auto-skipped or explicitly dismissed by
///   the user during this playback session. Once a segment is in [handledSegments],
///   `Auto` mode will not auto-seek it again if the user manually rewinds into it,
///   and `Prompt` mode will not re-show a dismissed pill while inside it.
SkipDecision? evaluateSkipSegment({
  required MediaSegments segments,
  required int positionMs,
  required int durationMs,
  required PlaybackSettings settings,
  required Set<SkipSegment> dismissedSegments,
  required Set<SkipSegment> autoSkippedSegments,
  required bool hasNextEpisode,
}) {
  if (segments.isEmpty || positionMs < 0) return null;

  for (final seg in segments.all) {
    final behavior = settings.skipBehaviorFor(seg.type);
    if (behavior == SkipBehavior.off) continue;
    if (!seg.contains(positionMs, durationMs)) continue;

    final isEndCreditsNextEp = seg.type == SegmentType.credits &&
        hasNextEpisode &&
        seg.reachesEndOfMedia(durationMs);

    final targetMs = seg.effectiveEndMs(durationMs);
    // If we neither have a valid seek target nor a next-episode transition,
    // we cannot act on this segment yet (e.g. open-ended credits before duration loads).
    if (targetMs == null && !isEndCreditsNextEp) continue;

    if (behavior == SkipBehavior.auto && !autoSkippedSegments.contains(seg)) {
      if (isEndCreditsNextEp) {
        return SkipDecision(
          kind: SkipActionKind.autoNextEpisode,
          segment: seg,
          targetMs: targetMs,
          advancesToNextEpisode: true,
        );
      }
      if (targetMs != null) {
        return SkipDecision(
          kind: SkipActionKind.autoSeek,
          segment: seg,
          targetMs: targetMs,
        );
      }
    }

    // Either behavior is Prompt, or the segment was already auto-skipped once
    // and the user manually scrubbed back into it (offer the prompt unless dismissed).
    if (!dismissedSegments.contains(seg)) {
      return SkipDecision(
        kind: SkipActionKind.showPrompt,
        segment: seg,
        targetMs: targetMs,
        advancesToNextEpisode: isEndCreditsNextEp,
      );
    }
  }

  return null;
}
