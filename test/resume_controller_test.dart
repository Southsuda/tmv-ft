/// The resume state machine, branch by branch. This is the seam the resume path
/// never had: every wedge the phone reproduced (seek before the demuxer rolls,
/// seek on a deadline, land-then-freeze) is one `sample()` sequence here.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/resume_controller.dart';

const target = Duration(milliseconds: 67589);

Duration ms(int v) => Duration(milliseconds: v);

/// Drives a controller with a list of (elapsed, position) observations and
/// returns every non-waiting outcome up to the terminal one, so a test reads
/// like the device log.
List<ResumeOutcome> drive(
  ResumeController c,
  List<(int elapsedMs, int positionMs)> samples,
) {
  final out = <ResumeOutcome>[];
  for (final (elapsed, position) in samples) {
    final r = c.sample(position: ms(position), elapsed: ms(elapsed));
    if (r == ResumeOutcome.waiting) continue;
    out.add(r);
    if (r == ResumeOutcome.accepted || r == ResumeOutcome.stalled) break;
  }
  return out;
}

/// Same as [drive] but every observation also carries the source duration,
/// for the duration-strictness group.
List<ResumeOutcome> driveDur(
  ResumeController c,
  List<(int elapsedMs, int positionMs, int durationMs)> samples,
) {
  final out = <ResumeOutcome>[];
  for (final (elapsed, position, duration) in samples) {
    final r = c.sample(
      position: ms(position),
      elapsed: ms(elapsed),
      duration: ms(duration),
    );
    if (r == ResumeOutcome.waiting) continue;
    out.add(r);
    if (r == ResumeOutcome.accepted || r == ResumeOutcome.stalled) break;
  }
  return out;
}

void main() {
  group('mpv honours Media(start:)', () {
    test('playhead already at the target: accepted, no seek at all', () {
      final c = ResumeController(target: target);
      // First sample after open is already at 67.5 s — mpv applied `start`.
      final out = drive(c, [(300, 67590), (600, 68200), (900, 68900)]);
      expect(out, [ResumeOutcome.accepted]);
      expect(
        c.sought,
        isFalse,
        reason: 'a resumable stream must stay seek-free',
      );
      expect(c.stage, ResumeStage.accepted);
      expect(c.describe(), contains('advancing'));
    });

    test('a keyframe a few seconds short still counts as resumed', () {
      final c = ResumeController(target: target);
      // Two samples with no movement are not enough any more: the playhead has
      // to advance, because a mocked position can sit on the target while the
      // pipeline is wedged.
      final out = drive(c, [(300, 63000), (600, 63100), (900, 64000)]);
      expect(out, [
        ResumeOutcome.accepted,
      ], reason: 'seeking to the preceding keyframe is a success');
    });
  });

  group('a stream that has to be seeked', () {
    test('waits for a rolling playhead before seeking', () {
      final c = ResumeController(target: target);
      // 0 over the first 12 s (still buffering): no seek may be issued.
      final out = drive(c, [(250, 0), (2000, 0), (6000, 0), (12000, 0)]);
      expect(
        out,
        isEmpty,
        reason: 'seeking into a non-rolling demuxer wedges it',
      );
      expect(c.stage, ResumeStage.awaitingPlayhead);
    });

    test(
      'seeks as soon as the playhead advances, then verifies the landing',
      () {
        final c = ResumeController(target: target);
        final out = drive(c, [
          (250, 0),
          (500, 400), // rolled -> seek
          (1200, 67500), // landed
          (2500, 68400), // moving again -> accepted
        ]);
        expect(out, [ResumeOutcome.seekNow, ResumeOutcome.accepted]);
        expect(c.sought, isTrue);
        expect(c.describe(), contains('after seek'));
      },
    );

    test('steady 250ms playback steps still count as rolling (regression)', () {
      // The device watcher samples every 250 ms; normal playback advances
      // ~250 ms per sample, never >300 ms between neighbours. A
      // consecutive-delta roll check therefore never fired — the seek was
      // left to timer jitter, hence intermittent resume.
      final c = ResumeController(target: target);
      final out = drive(c, [
        (250, 0),
        (500, 250),
        (750, 500), // rolled cumulatively -> seek
        (1500, 67500), // landed
        (2250, 68250), // moving -> accepted
      ]);
      expect(out, [ResumeOutcome.seekNow, ResumeOutcome.accepted]);
      expect(c.sought, isTrue);
    });

    test('a seek that does not land is retried once, then stalls', () {
      final c = ResumeController(target: target, maxSeeks: 2);
      final out = drive(c, [
        (250, 0),
        (500, 400), // seek #1
        (9000, 900), // 8.5 s later, still nowhere near -> second attempt
        (18000, 1000), // 9 s after that -> give up
      ]);
      expect(out, [
        ResumeOutcome.seekNow,
        ResumeOutcome.seekAgain,
        ResumeOutcome.stalled,
      ]);
    });

    test(
      'playback rolls from 0 but the seek only lands late — still accepted',
      () {
        final c = ResumeController(target: target);
        final out = drive(c, [
          (250, 0),
          (500, 400), // seek
          (2000, 1200), // rolled away from the start, seek in flight
          (4000, 60000),
          (5000, 67000), // landed within tolerance
          (6000, 68000), // moving -> accepted
        ]);
        expect(out, [ResumeOutcome.seekNow, ResumeOutcome.accepted]);
      },
    );
  });

  group('the wedges the phone actually produced', () {
    test(
      'lands on the target then freezes: stalled, so the embed takes over',
      () {
        final c = ResumeController(target: target);
        final out = drive(c, [
          (250, 0),
          (500, 400), // seek
          (1200, 67589), // landed exactly
          (4000, 67589), // frozen
          (12000, 67589), // freeze window expired -> one more seek
          (20000, 67589), // still frozen after it
          (30000, 67589), // retries exhausted -> stall
        ]);
        // The freeze now earns a seek first (that is what unwedges the 4K HLS
        // sources); only when the retry fails does the stream count as dead.
        expect(out.first, ResumeOutcome.seekNow);
        expect(out.contains(ResumeOutcome.seekAgain), isTrue);
        expect(out.last, ResumeOutcome.stalled);
        expect(c.stage, ResumeStage.stalled);
        expect(c.describe(), contains('stalled after'));
      },
    );

    test('never rolls: stalls instead of seeking into the dead stream', () {
      final c = ResumeController(
        target: target,
        openGrace: const Duration(seconds: 25),
      );
      final out = drive(c, [(250, 0), (24000, 0), (26000, 0)]);
      expect(out, [ResumeOutcome.stalled]);
      expect(
        c.sought,
        isFalse,
        reason: 'the deadline expiring must not be read as "seek anyway"',
      );
      expect(c.describe(), contains('never rolled'));
    });

    test('a playhead that starts rolling past the target never seeks', () {
      final c = ResumeController(target: target);
      // e.g. a stream whose timestamps do not start at 0: it is already past
      // the saved position, so the resume is satisfied by playing on.
      final out = drive(c, [
        (250, 0),
        (500, 70000),
        (1000, 70800),
        (1500, 71600),
      ]);
      expect(out, [ResumeOutcome.accepted]);
      expect(c.sought, isFalse);
    });
  });

  group('the 4K HLS wedge (movy / cno)', () {
    test('start honoured but frozen: seeks instead of claiming success', () {
      final c = ResumeController(target: target);
      // The real shape: mpv reports the target and then nothing moves for
      // seconds. Duration is known, picture is black.
      final out = drive(c, [(300, 165415), (2000, 165415), (9000, 165415)]);
      expect(
        out.first,
        ResumeOutcome.seekNow,
        reason: 'a frozen target must be unwedged with a seek',
      );
      expect(c.sought, isTrue);
    });
  });

  group('duration strictness', () {
    const stored100 = 6000000; // 100 min stream the position came from
    const target30 = 1800000; // 30 min — 30 % of it

    test('a longer cut fraction-scales the seek target', () {
      final c = ResumeController(
        target: ms(target30),
        storedDuration: ms(stored100),
      );
      final out = driveDur(c, [
        (250, 0, 6600000), // 110 min source: locks adjusted target
        (500, 400, 6600000), // rolled -> seek
        (1200, 1980000, 6600000), // landed on the scaled position
        (2500, 1980900, 6600000), // advancing -> accepted
      ]);
      expect(out, [ResumeOutcome.seekNow, ResumeOutcome.accepted]);
      expect(c.effectiveTarget, ms(1980000));
      expect(c.describe(), contains('adjusted'));
    });

    test(
      'landing on the unscaled position of a different cut is not accepted',
      () {
        final c = ResumeController(
          target: ms(target30),
          storedDuration: ms(stored100),
        );
        final out = driveDur(c, [
          (250, 0, 6600000),
          (500, 400, 6600000), // seek to 33:00 (scaled)
          (1200, 1800000, 6600000), // absolute 30:00 — wrong scene here
          (2000, 1800900, 6600000),
          (9500, 1801800, 6600000), // seek timeout -> retry
          (10500, 1980000, 6600000), // landed scaled
          (11500, 1980900, 6600000),
        ]);
        expect(out, [
          ResumeOutcome.seekNow,
          ResumeOutcome.seekAgain,
          ResumeOutcome.accepted,
        ]);
      },
    );

    test('same cut within 3% keeps the absolute target', () {
      final c = ResumeController(
        target: ms(target30),
        storedDuration: ms(stored100),
      );
      driveDur(c, [(250, 0, 6090000)]);
      expect(c.effectiveTarget, ms(target30));
      expect(c.lockedDuration, ms(6090000));
    });

    test('target beyond a shorter source stalls without seeking', () {
      final c = ResumeController(target: ms(3600000)); // 60 min, no stored dur
      final out = driveDur(c, [(250, 0, 1800000)]); // 30 min source
      expect(out, [ResumeOutcome.stalled]);
      expect(c.sought, isFalse);
    });

    test('an implausible source duration stalls without seeking', () {
      final c = ResumeController(
        target: ms(target30),
        storedDuration: ms(stored100),
      );
      final out = driveDur(c, [(250, 0, 1200000)]); // 20 min vs stored 100
      expect(out, [ResumeOutcome.stalled]);
      expect(c.sought, isFalse);
    });

    test('the end of the stream is not a landing', () {
      final c = ResumeController(
        target: ms(target30),
        storedDuration: ms(stored100),
      );
      final out = driveDur(c, [
        (250, 0, stored100),
        (500, 400, stored100), // seek
        (2000, 5995000, stored100), // playhead clamped at the ending
        (10500, 5996000, stored100), // timeout -> retry
        (14000, 1800000, stored100), // actually landed
        (15000, 1800900, stored100),
      ]);
      expect(out, [
        ResumeOutcome.seekNow,
        ResumeOutcome.seekAgain,
        ResumeOutcome.accepted,
      ]);
    });

    test('racing past the landing to the end retries, then can accept', () {
      final c = ResumeController(
        target: ms(target30),
        storedDuration: ms(stored100),
      );
      final out = driveDur(c, [
        (250, 0, stored100),
        (500, 400, stored100), // seek
        (1200, 1800000, stored100), // landed
        (2000, 5999000, stored100), // raced to the end — retry seek
        (3000, 1800000, stored100), // landed again
        (4000, 1800900, stored100), // advancing
      ]);
      expect(out, [
        ResumeOutcome.seekNow,
        ResumeOutcome.seekAgain,
        ResumeOutcome.accepted,
      ]);
    });
  });

  group('bookkeeping', () {
    test('outcomes are sticky: nothing changes after accepted', () {
      final c = ResumeController(target: target);
      drive(c, [(300, 67589), (600, 68400)]);
      expect(c.stage, ResumeStage.accepted);
      expect(
        c.sample(position: ms(0), elapsed: ms(20000)),
        ResumeOutcome.accepted,
      );
    });

    test('outcomes are sticky after stalled too', () {
      final c = ResumeController(
        target: target,
        openGrace: const Duration(seconds: 1),
      );
      drive(c, [(250, 0), (2000, 0)]);
      expect(c.stage, ResumeStage.stalled);
      expect(
        c.sample(position: ms(40000), elapsed: ms(3000)),
        ResumeOutcome.stalled,
      );
    });

    test('zero tolerance still accepts an exact landing', () {
      final c = ResumeController(
        target: const Duration(seconds: 90),
        tolerance: Duration.zero,
      );
      final out = drive(c, [(500, 90000), (800, 90700)]);
      expect(out, [ResumeOutcome.accepted]);
    });
  });
}
