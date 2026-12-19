/// The decision logic behind a native (libmpv) resume, with no libmpv types in
/// it.
///
/// Why this is its own class: resuming a network stream is not "seek to X". On
/// the debrid HLS sources a seek issued before the demuxer is rolling lands and
/// then *wedges* the pipeline (`buf:0.00`, playhead frozen, the connection
/// eventually drops and playback restarts at 0). The old code waited for a
/// playhead with an 8 s deadline and then seeked anyway — the deadline expiring
/// was exactly the case the seek could not survive, so it fired the wedge on
/// every slow stream and the saved position got overwritten with the frozen
/// value.
///
/// So the rules here are:
///
///   * if mpv honoured `Media(start:)` (the playhead is already at the target)
///     — accept, never seek at all;
///   * only seek once the playhead is *rolling*, i.e. it advanced between two
///     samples — the state a manual seek happens in;
///   * never seek on a deadline;
///   * a stream that never rolls, a seek that never lands, or a playhead that
///     lands and then freezes all end in [ResumeOutcome.stalled], which the
///     caller turns into a hand-off to the embed player (whose `startAt=` on the
///     URL is proven to work).
///
/// Time is passed in, never read from the clock, so every branch is a unit
/// test. See `test/resume_controller_test.dart`.
library;

import '../resume_guard.dart';

/// What the caller should do after a sample.
enum ResumeOutcome {
  /// Nothing yet — keep sampling.
  waiting,

  /// The playhead is rolling and away from the target: seek now.
  seekNow,

  /// The first seek did not land inside the timeout: try once more.
  seekAgain,

  /// The playhead is at the target and moving. Resume succeeded.
  accepted,

  /// This stream cannot serve from the target. Hand off to the embed player.
  stalled,
}

/// Where the state machine currently is, for logging.
enum ResumeStage {
  /// Waiting for the demuxer to roll (or for `start` to be honoured).
  awaitingPlayhead,
  seeking,
  verifying,
  accepted,
  stalled,
}

class ResumeController {
  ResumeController({
    required this.target,
    this.tolerance = const Duration(seconds: 5),
    this.rollEpsilon = const Duration(milliseconds: 300),
    this.openGrace = const Duration(seconds: 25),
    this.seekTimeout = const Duration(seconds: 8),
    this.freezeWindow = const Duration(seconds: 8),
    this.maxSeeks = 2,
    this.storedDuration = Duration.zero,
  }) : _effectiveTarget = target,
       assert(target > Duration.zero);

  /// Where the user left off, in the timeline of the stream whose duration
  /// was [storedDuration].
  final Duration target;

  /// Duration of the stream the saved position came from (0 = unknown).
  /// When a sample reports this source's duration, [target] is translated
  /// into this source's timeline (see `adjustedResumeTargetMs`): same cut
  /// stays absolute, a different cut is fraction-scaled, an implausible or
  /// too-short source stalls instead of seeking into its ending.
  final Duration storedDuration;

  /// How close counts as "at the target". mpv seeks to a keyframe, so a few
  /// seconds short is a success, not a failure.
  final Duration tolerance;

  /// How much the playhead has to move between two samples to count as
  /// rolling.
  final Duration rollEpsilon;

  /// Give the demuxer this long to produce a moving playhead before giving up.
  /// Expiring here is a *stall*, not a licence to seek.
  final Duration openGrace;

  /// How long a seek has to land before it is retried.
  final Duration seekTimeout;

  /// How long the playhead may sit still *after* landing on the target before
  /// it counts as the HLS freeze.
  final Duration freezeWindow;

  /// Total seeks allowed (1 first attempt + retries).
  final int maxSeeks;

  ResumeStage _stage = ResumeStage.awaitingPlayhead;
  Duration? _firstPosition;
  bool _rolled = false;
  int _seeks = 0;
  Duration _actionAt = Duration.zero;
  Duration _preSeek = Duration.zero;
  Duration _landedAt = Duration.zero;

  /// [target] translated into this source's timeline; equals [target] until
  /// the source duration is known (and forever when it never arrives).
  Duration _effectiveTarget;
  Duration? _lockedDuration;

  ResumeStage get stage => _stage;

  /// True once [sample] returned a seek, so logging can say whether mpv's
  /// `start` did the job on its own.
  bool get sought => _seeks > 0;

  /// The position the seek landed on, when known.
  Duration? get landedAt => _stage == ResumeStage.verifying ? _landedAt : null;

  /// Where seeks should actually go: [target] adjusted for this source's
  /// duration. Callers seek here, not to [target].
  Duration get effectiveTarget => _effectiveTarget;

  /// This source's locked duration, once reported.
  Duration? get lockedDuration => _lockedDuration;

  /// Feed one observation. [elapsed] is time since `open` was called.
  /// [duration] is this source's total length as currently reported (zero
  /// when not known yet); the first positive value locks the effective
  /// target for the rest of the resume.
  ResumeOutcome sample({
    required Duration position,
    required Duration elapsed,
    Duration duration = Duration.zero,
  }) {
    if (_stage != ResumeStage.accepted &&
        _stage != ResumeStage.stalled &&
        _lockedDuration == null &&
        duration > Duration.zero) {
      final adjusted = adjustedResumeTargetMs(
        targetMs: target.inMilliseconds,
        storedDurationMs: storedDuration.inMilliseconds,
        sourceDurationMs: duration.inMilliseconds,
      );
      if (adjusted < 0) {
        // This source is a different/impossibly-cut stream, or too short to
        // contain the saved point. Seeking would land on its ending and
        // "complete" the title — hand off instead.
        _stage = ResumeStage.stalled;
        return ResumeOutcome.stalled;
      }
      _lockedDuration = duration;
      _effectiveTarget = Duration(milliseconds: adjusted);
    }
    switch (_stage) {
      case ResumeStage.accepted:
        return ResumeOutcome.accepted;
      case ResumeStage.stalled:
        return ResumeOutcome.stalled;
      case ResumeStage.awaitingPlayhead:
        return _sampleAwaiting(position, elapsed);
      case ResumeStage.seeking:
        return _sampleSeeking(position, elapsed);
      case ResumeStage.verifying:
        return _sampleVerifying(position, elapsed);
    }
  }

  /// Is [position] at the (duration-adjusted) target? Two-sided when this
  /// source's duration is known: the old one-sided `>= target - tolerance`
  /// also accepted a playhead parked at the *end* of the stream (a seek
  /// clamped to the last segment, a wrong/short source) as a successful
  /// landing. Overshoot is capped at a keyframe-ish window; anything beyond
  /// it is "not landed", which retries the seek instead of completing.
  bool _atTarget(Duration position) {
    if (position < _effectiveTarget - tolerance) return false;
    final dur = _lockedDuration;
    if (dur == null) return true;
    final overshoot = dur * 0.01 > const Duration(seconds: 10)
        ? dur * 0.01
        : const Duration(seconds: 10);
    return position <= _effectiveTarget + overshoot;
  }

  ResumeOutcome _sampleAwaiting(Duration position, Duration elapsed) {
    // mpv applies `Media(start:)` in its `on_load` hook, so a working
    // `--start` already has the playhead at the target before playback
    // begins.
    //
    // It is NOT proof that decoding works. On the 4K HLS sources (movy, cno)
    // `--start` lands the playhead on the target and then wedges: duration is
    // known, the clock sits still, and the picture is black. Accepting on
    // position alone turned that into "resume succeeded" and left the viewer
    // staring at a frozen frame. Verify that it advances first — `verifying`
    // does exactly that, and escalates to a real seek if it does not.
    if (_atTarget(position)) {
      _landedAt = position;
      _actionAt = elapsed;
      _stage = ResumeStage.verifying;
      return ResumeOutcome.waiting;
    }

    // Rolling = the playhead advanced cumulatively from where it first
    // appeared. A stream that is still loading reports 0 over and over, and
    // that is precisely the state a seek cannot survive.
    //
    // This must NOT be a consecutive-sample delta: the watcher samples
    // faster than the 300 ms epsilon (100 ms cadence; playback advances
    // ~100 ms per sample), so a >300 ms step between neighbours may never
    // happen — the seek then never fires (or fires only when timer jitter
    // stretches one interval), which is exactly the intermittent
    // "sometimes resumes, sometimes starts at ~6 s" behaviour.
    _firstPosition ??= position;
    if (position > _firstPosition! + rollEpsilon) {
      _rolled = true;
    }

    if (_rolled) {
      return _startSeek(position, elapsed);
    }
    if (elapsed >= openGrace) {
      // Never rolled: the source is dead or still buffering forever. Do not
      // seek into it — that is what produced the frozen-frame bug.
      _stage = ResumeStage.stalled;
      return ResumeOutcome.stalled;
    }
    return ResumeOutcome.waiting;
  }

  ResumeOutcome _startSeek(Duration position, Duration elapsed) {
    _seeks++;
    _preSeek = position;
    _actionAt = elapsed;
    _stage = ResumeStage.seeking;
    return _seeks == 1 ? ResumeOutcome.seekNow : ResumeOutcome.seekAgain;
  }

  ResumeOutcome _sampleSeeking(Duration position, Duration elapsed) {
    if (_atTarget(position)) {
      _landedAt = position;
      _actionAt = elapsed;
      _stage = ResumeStage.verifying;
      return ResumeOutcome.waiting;
    }
    if (elapsed - _actionAt >= seekTimeout) {
      if (_seeks < maxSeeks) {
        return _startSeek(position, elapsed);
      }
      _stage = ResumeStage.stalled;
      return ResumeOutcome.stalled;
    }
    // A seek that silently did nothing leaves the playhead where it was, which
    // looks exactly like a slow one — hence the timeout above rather than an
    // immediate verdict.
    if (position > _preSeek) _preSeek = position;
    return ResumeOutcome.waiting;
  }

  ResumeOutcome _sampleVerifying(Duration position, Duration elapsed) {
    // A playhead that raced past the landing window to the stream's end is
    // not a resume — it is the seek clamping to the final segment. Treat it
    // like the freeze below: retry the seek, then hand off.
    if (!_atTarget(position) && position > _effectiveTarget) {
      if (_seeks < maxSeeks) {
        return _startSeek(_landedAt, elapsed);
      }
      _stage = ResumeStage.stalled;
      return ResumeOutcome.stalled;
    }
    if (position > _landedAt + rollEpsilon) {
      _stage = ResumeStage.accepted;
      _landedAt = position;
      return ResumeOutcome.accepted;
    }
    if (elapsed - _actionAt >= freezeWindow) {
      // Landed on the target with no progress: the HLS wedge. A seek is what
      // unwedges it, so try that before declaring the stream unusable.
      if (_seeks < maxSeeks) {
        return _startSeek(_landedAt, elapsed);
      }
      _stage = ResumeStage.stalled;
      return ResumeOutcome.stalled;
    }
    return ResumeOutcome.waiting;
  }

  /// One-line reason for a log, using the numbers that decided it.
  String describe() {
    final ms = target.inMilliseconds;
    final eff = _effectiveTarget.inMilliseconds;
    final dur = _lockedDuration?.inMilliseconds;
    final adjusted = eff != ms
        ? ' [adjusted $eff${dur != null ? 'ms of ${dur}ms source' : 'ms'}]'
        : '';
    switch (_stage) {
      case ResumeStage.accepted:
        return sought
            ? 'resume ok after seek (landed ${_landedAt.inMilliseconds}ms of ${ms}ms)$adjusted'
            : 'resume ok, start honoured and advancing (${_landedAt.inMilliseconds}ms of ${ms}ms)$adjusted';
      case ResumeStage.stalled:
        return sought
            ? 'resume stalled after ${_seeks} seek(s) (wanted ${ms}ms)$adjusted'
            : 'resume stalled: playhead never rolled (wanted ${ms}ms)$adjusted';
      case ResumeStage.seeking:
        return 'resume seeking ${eff}ms (attempt $_seeks)$adjusted';
      case ResumeStage.verifying:
        return 'resume landed ${_landedAt.inMilliseconds}ms, verifying$adjusted';
      case ResumeStage.awaitingPlayhead:
        return 'resume waiting for playhead (wanted ${ms}ms)$adjusted';
    }
  }
}
