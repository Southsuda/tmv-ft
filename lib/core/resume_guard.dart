/// The one rule that decides whether a playback position may be written to
/// continue-watching.
///
/// Why this exists: both players write progress from a timer/bridge while the
/// stream is still opening, and the first reading is whatever the player happens
/// to report — 0, or a few seconds — *before* the resume seek has been applied.
/// Writing that is how a saved 1m 7s becomes 0s or 5s, which is the bug the user
/// keeps hitting. The old guard in the native player (`_startAtMs > 0 &&
/// position < 10s`) was one case of this; the embed player had none at all.
///
/// The rule is deliberately strict about downward writes: progress may
/// NEVER move below the position stored when the player opened, at any
/// elapsed time — the one exception is the viewer setting resume behaviour
/// to "Always Start Over" ([allowReset]), which is a standing instruction,
/// not a per-tap decision. Deliberate rewinds, prompt mis-taps and failed
/// seeks therefore cannot destroy a saved position; playback simply talks
/// past the floor again once the playhead climbs back to it.
library;

/// How long after `open` a short position is still treated as "the seek has not
/// landed yet" rather than "the user rewound".
const Duration kResumeSettleWindow = Duration(seconds: 45);

/// How close to the requested offset counts as "at the offset" — mpv and the
/// embeds both seek to keyframes.
const Duration kResumeTolerance = Duration(seconds: 5);

/// A "Start over" that is followed by a sub-10-second reading inside this window
/// is treated as a mis-tap, not a decision: the buttons sit next to each other,
/// and an instant tap on "Resume" has landed on "Start over" in practice. The
/// old position survives until the user has genuinely watched something.
const Duration kStartOverGrace = Duration(seconds: 30);
const int kStartOverFloorMs = 10000;

/// Duration strictness. A reported duration is only believable when it could
/// plausibly be the same title/episode as the one on disk:
///
/// * against TMDB's runtime (movies only — an episode runtime is an average
///   across a season, so TV never passes an expected value here): within
///   [kExpectedDurationMinRatio]..[kExpectedDurationMaxRatio]. Extended cuts
///   run ~5-10 % long; an advert or trailer is <50 %, a bogus/live window is
///   >160 %.
/// * against the duration already stored for this title: within
///   [kStoredDurationMinRatio]..[kStoredDurationMaxRatio].
///
/// Outside those bands the reading is refused outright — a position paired
/// with a wrong duration poisons the Continue Watching fraction, the 95 %
/// finished filter, and the next resume target all at once.
const double kExpectedDurationMinRatio = 0.5;
const double kExpectedDurationMaxRatio = 1.6;
const double kStoredDurationMinRatio = 0.5;
const double kStoredDurationMaxRatio = 2.0;

/// Same-cut band for [adjustedResumeTargetMs]: durations within ±3 % are the
/// same cut, so the absolute position carries over unchanged. Beyond it (but
/// inside the plausible band) the resume point is scaled by fraction.
const double kSameCutMinRatio = 0.97;
const double kSameCutMaxRatio = 1.03;

/// A resume target must end at least this far before the source does: landing
/// inside the last seconds reads as "finished" (auto-advance / drop from CW),
/// not as a resume.
const int kResumeEndGuardMs = 5000;

/// Fraction at/above which a stored position is effectively the ending:
/// resuming there just completes the title/episode immediately.
const double kResumeFinishedFraction = 0.98;

bool _inRatioBand(int valueMs, int referenceMs, double minR, double maxR) {
  if (referenceMs <= 0) return false;
  final ratio = valueMs / referenceMs;
  return ratio >= minR && ratio <= maxR;
}

/// Returns the position to persist, or null when this write must be skipped.
///
/// * [positionMs] — what the player currently reports.
/// * [durationMs] — what the player currently reports as the total.
/// * [expectedStartMs] — the offset this player was opened at (0 = none).
/// * [storedMs] — the position already on disk when this player opened. It acts
///   as a floor: a first tick of 521 ms must never replace 5 m 18 s, whatever the
///   player believes it was asked to do.
/// * [elapsedSinceOpenMs] — wall time since the media was opened.
/// * [allowReset] — the ONLY circumstance under which progress may move
///   back to (near) zero: the viewer's resume-behaviour setting is
///   "Always Start Over". Prompt taps, scrubs to the beginning, failed
///   resume seeks and decoder glitches never qualify — a position below
///   the stored floor is simply never written. Callers derive this from
///   settings (`resumeBehavior == 'Never'`), never from a tap.
/// * [storedDurationMs] — the duration already on disk for this title (0 when
///   none). A reported duration wildly different from it is a different video
///   (advert, trailer, wrong episode) or a bogus live window: refused.
/// * [expectedDurationMs] — TMDB runtime in ms, movies only (0 otherwise).
///   When present it is the strictest reference: the reported duration must
///   sit inside the expected band, and meeting it also rehabilitates a
///   corrupt stored duration.
int? progressToPersist({
  required int positionMs,
  required int durationMs,
  required int expectedStartMs,
  required int elapsedSinceOpenMs,
  int storedMs = 0,
  int storedDurationMs = 0,
  int expectedDurationMs = 0,
  bool allowReset = false,
  Duration tolerance = kResumeTolerance,
}) {
  // A player that is not playing yet has nothing to say about progress.
  if (positionMs <= 0) return null;
  if (durationMs <= 0) return null;

  // Physically impossible reading: the playhead cannot be past the end of
  // the stream it is playing. This is a seek overshoot or a player glitch,
  // and pairing it with this duration would store a fraction >1.
  if (positionMs > durationMs) return null;

  // Duration plausibility (see the band constants above). "Start over" does
  // not waive this: the position may be intentional, the duration of an
  // advert never is.
  final reference = expectedDurationMs > 0
      ? expectedDurationMs
      : storedDurationMs;
  if (expectedDurationMs > 0) {
    if (!_inRatioBand(
      durationMs,
      expectedDurationMs,
      kExpectedDurationMinRatio,
      kExpectedDurationMaxRatio,
    )) {
      return null;
    }
  } else if (storedDurationMs > 0 &&
      !_inRatioBand(
        durationMs,
        storedDurationMs,
        kStoredDurationMinRatio,
        kStoredDurationMaxRatio,
      )) {
    return null;
  }
  // Sub-minute "durations" against a known feature-length reference are
  // adverts/trailers, never the title.
  if (reference > 0 && durationMs < 60000) return null;

  if (allowReset) {
    // Resume behaviour is "Always Start Over" — a low position is the
    // configured intent. Even then, 521 ms inside the grace window is a
    // decoder that has not started, never a decision worth keeping; once
    // the playhead passes [kStartOverFloorMs] the overwrite is honoured.
    final stillEarly = elapsedSinceOpenMs < kStartOverGrace.inMilliseconds;
    if (stillEarly && positionMs < kStartOverFloorMs) return null;
    return positionMs;
  }

  // VERY STRICT floor, no expiry: a reading below *either* the offset we
  // asked for or the position already on disk is never progress, at any
  // elapsed time. The old rule released this after a settle window, which
  // is how a failed resume seek (or a scrub to 0, or a mis-tapped prompt
  // button) quietly rewrote a saved 49 % position to ~0 once 45 s passed.
  // The stored value matters because `expectedStartMs` can legitimately be
  // 0 (the player was not told to resume) while the row still says 5 m 18 s.
  // Callers pass the position stored at open and must not let it follow
  // writes downward during the session.
  final floor = expectedStartMs > storedMs ? expectedStartMs : storedMs;
  if (floor <= 0) return positionMs;

  if (positionMs < floor - tolerance.inMilliseconds) return null;

  return positionMs;
}

/// Whether a stored (progress, duration) pair may be offered as a resume
/// point at all. Strict on duration:
///
/// * no progress — nothing to resume;
/// * progress past the stored duration — corrupt pair (written by an older
///   bug, or a duration that later shrank): the absolute position is a lie;
/// * progress at/above [kResumeFinishedFraction] of the duration — the
///   title is effectively finished; resuming lands on the ending;
/// * progress beyond 160 % of TMDB's runtime when [expectedMs] is known —
///   equally impossible for a movie.
///
/// A zero [durationMs] (never recorded) cannot be cross-checked, so any
/// plausible absolute progress is accepted.
bool isUsableResumePoint({
  required int progressMs,
  int durationMs = 0,
  int expectedMs = 0,
}) {
  if (progressMs <= 0) return false;
  if (expectedMs > 0 && progressMs > expectedMs * 1.6) return false;
  if (durationMs > 0) {
    if (progressMs > durationMs) return false;
    if (progressMs >= durationMs * kResumeFinishedFraction) return false;
  }
  return true;
}

/// The duration to store for a title. Replaces the old "never shrink"
/// monotonic max, which inflated forever once one bogus source reported a
/// huge duration and could never self-heal:
///
/// * nothing reported — keep the stored one;
/// * nothing stored — adopt the reported one;
/// * reported inside the TMDB expected band — adopt it (this is also what
///   rehabilitates a corrupt stored duration);
/// * reported within ±25 %/33 % of the stored one — same cut, small drift:
///   adopt it;
/// * anything else — keep the stored (locked) duration; the reported one
///   belongs to a different cut or a wrong stream.
int trustedDurationMs({
  required int reportedMs,
  required int storedMs,
  int expectedMs = 0,
}) {
  if (reportedMs <= 0) return storedMs;
  if (storedMs <= 0) return reportedMs;
  if (expectedMs > 0 &&
      _inRatioBand(
        reportedMs,
        expectedMs,
        kExpectedDurationMinRatio,
        kExpectedDurationMaxRatio,
      )) {
    return reportedMs;
  }
  if (reportedMs >= storedMs * 0.75 && reportedMs <= storedMs * 1.33) {
    return reportedMs;
  }
  return storedMs;
}

/// Translates a resume [targetMs] — expressed in the timeline of a stream
/// whose duration was [storedDurationMs] — into the timeline of a new source
/// whose duration is [sourceDurationMs].
///
/// * source duration unknown — target unchanged (cannot validate yet);
/// * same cut (durations within ±3 %) — target unchanged;
/// * plausibly a different cut — scaled by fraction, so 30:00 of a 100 min
///   cut lands at 30 % of the new source instead of at an absolute 30:00
///   that may be a different scene after an inserted/removed reel;
/// * implausible (outside the 0.5–2.0 band) or landing within
///   [kResumeEndGuardMs] of the source end — `-1`: this source cannot serve
///   the resume point. Callers must not seek; they hand off instead.
int adjustedResumeTargetMs({
  required int targetMs,
  required int storedDurationMs,
  required int sourceDurationMs,
}) {
  if (targetMs <= 0) return targetMs;
  if (sourceDurationMs <= 0) return targetMs;

  int candidate;
  if (storedDurationMs <= 0) {
    candidate = targetMs;
  } else {
    final ratio = sourceDurationMs / storedDurationMs;
    if (ratio < kStoredDurationMinRatio || ratio > kStoredDurationMaxRatio) {
      return -1;
    }
    candidate = (ratio >= kSameCutMinRatio && ratio <= kSameCutMaxRatio)
        ? targetMs
        : (targetMs * ratio).round();
  }
  if (candidate >= sourceDurationMs - kResumeEndGuardMs) return -1;
  return candidate;
}
