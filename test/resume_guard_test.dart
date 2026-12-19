/// The progress-write rule. This is the seam that was missing when "resume"
/// kept turning 1m 7s into 0s: both players wrote whatever the decoder reported
/// while the seek was still in flight.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/resume_guard.dart';

void main() {
  group('a resumed title is protected while the seek settles', () {
    test('the 5 s reading that arrives before the seek is not written', () {
      expect(
        progressToPersist(
          positionMs: 5000,
          durationMs: 8884125,
          expectedStartMs: 67589,
          elapsedSinceOpenMs: 4000,
        ),
        isNull,
        reason: 'this is exactly the reading that overwrote 67 s with 5 s',
      );
    });

    test('once the playhead is at the target it is written', () {
      expect(
        progressToPersist(
          positionMs: 68400,
          durationMs: 8884125,
          expectedStartMs: 67589,
          elapsedSinceOpenMs: 12000,
        ),
        68400,
      );
    });

    test('a keyframe a few seconds short of the target still counts', () {
      expect(
        progressToPersist(
          positionMs: 63000,
          durationMs: 8884125,
          expectedStartMs: 67589,
          elapsedSinceOpenMs: 8000,
        ),
        63000,
      );
    });

    test('zero is never written when a resume was requested', () {
      expect(
        progressToPersist(
          positionMs: 0,
          durationMs: 8884125,
          expectedStartMs: 67589,
          elapsedSinceOpenMs: 30000,
        ),
        isNull,
      );
    });
  });

  group('very strict floor: only Always Start Over may reset', () {
    test('a rewind below the floor is refused at ANY elapsed time', () {
      for (final elapsed in [60000, 600000, 3600000]) {
        expect(
          progressToPersist(
            positionMs: 20000,
            durationMs: 8884125,
            expectedStartMs: 67589,
            storedMs: 67589,
            elapsedSinceOpenMs: elapsed,
          ),
          isNull,
          reason:
              'no settle expiry: below-floor writes are refused forever '
              'unless the behaviour is Always Start Over (elapsed=$elapsed)',
        );
      }
    });

    test('a failed resume seek can never drag progress to ~0', () {
      // The Skyfall case: saved at 49%, seek never lands, playhead sits at
      // 5 s. Even 5 minutes in, that reading must not be written.
      expect(
        progressToPersist(
          positionMs: 5000,
          durationMs: 8590282,
          expectedStartMs: 4216587,
          storedMs: 4216587,
          elapsedSinceOpenMs: 300000,
        ),
        isNull,
      );
    });

    test(
      'allowReset (Always Start Over) is honoured once actually watched',
      () {
        expect(
          progressToPersist(
            positionMs: 12000,
            durationMs: 8884125,
            expectedStartMs: 0,
            storedMs: 67589,
            elapsedSinceOpenMs: 20000,
            allowReset: true,
          ),
          12000,
        );
        // ...but not by the 3-second reading, which is a decoder that has not
        // started (this is the case that wiped 5m18s).
        expect(
          progressToPersist(
            positionMs: 3000,
            durationMs: 8884125,
            expectedStartMs: 0,
            storedMs: 67589,
            elapsedSinceOpenMs: 2000,
            allowReset: true,
          ),
          isNull,
        );
      },
    );

    test('at-or-above the floor still writes normally', () {
      expect(
        progressToPersist(
          positionMs: 70000,
          durationMs: 8884125,
          expectedStartMs: 67589,
          storedMs: 67589,
          elapsedSinceOpenMs: 60000,
        ),
        70000,
      );
    });
  });

  group('titles that were never resumed behave as before', () {
    test('a fresh title writes its progress from the first tick', () {
      expect(
        progressToPersist(
          positionMs: 3000,
          durationMs: 8884125,
          expectedStartMs: 0,
          elapsedSinceOpenMs: 1000,
        ),
        3000,
      );
    });

    test('a duration that has not arrived yet is not written', () {
      expect(
        progressToPersist(
          positionMs: 3000,
          durationMs: 0,
          expectedStartMs: 0,
          elapsedSinceOpenMs: 1000,
        ),
        isNull,
        reason: '0 duration makes the row unusable and breaks the 95 % filter',
      );
    });
  });

  group('the stored position is a floor, even with no resume target', () {
    test('an instant Resume that opens at 0 cannot write 521 ms', () {
      // The reported bug: quit the app, reopen, tap Resume before the player
      // knows where to start; the decoder reports ~0.5 s and it overwrote 5 m.
      expect(
        progressToPersist(
          positionMs: 521,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 3000,
        ),
        isNull,
      );
    });

    test('once the playhead passes the stored position it writes again', () {
      expect(
        progressToPersist(
          positionMs: 320000,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 20000,
        ),
        320000,
      );
    });

    test('allowReset overrides the floor only past the grace window', () {
      expect(
        progressToPersist(
          positionMs: 21000,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 25000,
          allowReset: true,
        ),
        21000,
      );
    });

    test('a title with no stored progress is unaffected', () {
      expect(
        progressToPersist(
          positionMs: 521,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 0,
          elapsedSinceOpenMs: 3000,
        ),
        521,
      );
    });
  });

  group('even allowReset cannot write a not-started decoder reading', () {
    test('521 ms right after open is refused', () {
      expect(
        progressToPersist(
          positionMs: 521,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 2000,
          allowReset: true,
        ),
        isNull,
      );
    });

    test('once the playhead really advances, allowReset overwrites', () {
      expect(
        progressToPersist(
          positionMs: 15000,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 20000,
          allowReset: true,
        ),
        15000,
      );
    });

    test('allowReset genuinely watched from the beginning still wins', () {
      expect(
        progressToPersist(
          positionMs: 40000,
          durationMs: 7553657,
          expectedStartMs: 0,
          storedMs: 318130,
          elapsedSinceOpenMs: 50000,
          allowReset: true,
        ),
        40000,
      );
    });
  });

  group('duration strictness: readings that cannot be this title', () {
    const twoHours = 7200000;

    test('position past the reported duration is impossible — refused', () {
      expect(
        progressToPersist(
          positionMs: 90000,
          durationMs: 60000,
          expectedStartMs: 0,
          elapsedSinceOpenMs: 60000,
        ),
        isNull,
      );
    });

    test('a duration shrunk below half the stored one is another video', () {
      expect(
        progressToPersist(
          positionMs: 30000,
          durationMs: 1800000, // 30 min "film" vs a stored 2 h
          expectedStartMs: 0,
          storedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
        ),
        isNull,
      );
    });

    test('a duration beyond double the stored one is a bogus window', () {
      expect(
        progressToPersist(
          positionMs: 30000,
          durationMs: 20000000,
          expectedStartMs: 0,
          storedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
        ),
        isNull,
      );
    });

    test('same-cut duration drift is still written', () {
      expect(
        progressToPersist(
          positionMs: 300000,
          durationMs: 7300000,
          expectedStartMs: 0,
          storedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
        ),
        300000,
      );
    });

    test('TMDB runtime band rejects an advert-length duration', () {
      expect(
        progressToPersist(
          positionMs: 60000,
          durationMs: 120000, // 2 min advert for a 2 h film
          expectedStartMs: 0,
          expectedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
        ),
        isNull,
      );
    });

    test('meeting the TMDB band rehabilitates a corrupt stored duration', () {
      // Stored duration is 3x the real film (old monotonic-max damage), but
      // this reading agrees with TMDB — it must be allowed through so the
      // row can heal instead of refusing progress forever.
      expect(
        progressToPersist(
          positionMs: 300000,
          durationMs: 7900000, // extended cut, 1.097x TMDB
          expectedStartMs: 0,
          storedDurationMs: 20000000,
          expectedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
        ),
        300000,
      );
    });

    test('a sub-minute duration against a known reference is refused', () {
      expect(
        progressToPersist(
          positionMs: 30000,
          durationMs: 45000,
          expectedStartMs: 0,
          storedDurationMs: 60000, // in-band ratio, but < 60 s
          elapsedSinceOpenMs: 60000,
        ),
        isNull,
      );
    });

    test('"Start over" does not waive the duration band', () {
      expect(
        progressToPersist(
          positionMs: 15000,
          durationMs: 1800000,
          expectedStartMs: 0,
          storedDurationMs: twoHours,
          elapsedSinceOpenMs: 60000,
          allowReset: true,
        ),
        isNull,
      );
    });

    test('no duration reference keeps the old behaviour', () {
      expect(
        progressToPersist(
          positionMs: 30000,
          durationMs: 1800000,
          expectedStartMs: 0,
          elapsedSinceOpenMs: 60000,
        ),
        30000,
      );
    });
  });

  group('isUsableResumePoint', () {
    test('progress beyond its own duration is corrupt', () {
      expect(
        isUsableResumePoint(progressMs: 90000, durationMs: 60000),
        isFalse,
      );
    });

    test('at/above 98% is the ending, not a resume point', () {
      expect(
        isUsableResumePoint(progressMs: 98000, durationMs: 100000),
        isFalse,
      );
      expect(
        isUsableResumePoint(progressMs: 97999, durationMs: 100000),
        isTrue,
      );
    });

    test('zero progress is nothing to resume', () {
      expect(isUsableResumePoint(progressMs: 0, durationMs: 100000), isFalse);
    });

    test('an unrecorded duration cannot disqualify an absolute position', () {
      expect(isUsableResumePoint(progressMs: 318000), isTrue);
    });

    test('position beyond 160% of the TMDB runtime is impossible', () {
      expect(
        isUsableResumePoint(progressMs: 12000000, expectedMs: 7200000),
        isFalse,
      );
      expect(
        isUsableResumePoint(progressMs: 9000000, expectedMs: 7200000),
        isTrue,
      );
    });
  });

  group('trustedDurationMs', () {
    test('nothing reported keeps the stored duration', () {
      expect(trustedDurationMs(reportedMs: 0, storedMs: 7200000), 7200000);
    });

    test('nothing stored adopts the reported duration', () {
      expect(trustedDurationMs(reportedMs: 7200000, storedMs: 0), 7200000);
    });

    test('same-cut drift is adopted', () {
      expect(
        trustedDurationMs(reportedMs: 7300000, storedMs: 7200000),
        7300000,
      );
      expect(
        trustedDurationMs(reportedMs: 5400000, storedMs: 7200000),
        5400000,
      );
    });

    test('an advert-length report does not shrink the stored duration', () {
      expect(trustedDurationMs(reportedMs: 120000, storedMs: 7200000), 7200000);
    });

    test('a bogus huge report does not inflate the stored duration', () {
      // The old monotonic max() locked this in forever.
      expect(
        trustedDurationMs(reportedMs: 20000000, storedMs: 7200000),
        7200000,
      );
    });

    test('TMDB agreement rehabilitates a corrupt stored duration', () {
      expect(
        trustedDurationMs(
          reportedMs: 7200000,
          storedMs: 20000000,
          expectedMs: 7200000,
        ),
        7200000,
      );
    });
  });

  group('adjustedResumeTargetMs', () {
    test('unknown source duration leaves the target absolute', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 0,
        ),
        1800000,
      );
    });

    test('same cut (within 3%) stays absolute', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 6030000,
        ),
        1800000,
      );
    });

    test('a longer cut is fraction-scaled', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 6600000,
        ),
        1980000,
      );
    });

    test('a shorter cut is fraction-scaled', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 5400000,
        ),
        1620000,
      );
    });

    test('an implausible duration ratio is refused (-1)', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 1200000,
        ),
        -1,
      );
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 6000000,
          sourceDurationMs: 18000000,
        ),
        -1,
      );
    });

    test('a target at the source ending is refused (-1)', () {
      expect(
        adjustedResumeTargetMs(
          targetMs: 5996000,
          storedDurationMs: 6000000,
          sourceDurationMs: 6000000,
        ),
        -1,
      );
      // With no stored duration the absolute target is still end-checked.
      expect(
        adjustedResumeTargetMs(
          targetMs: 5996000,
          storedDurationMs: 0,
          sourceDurationMs: 6000000,
        ),
        -1,
      );
      expect(
        adjustedResumeTargetMs(
          targetMs: 1800000,
          storedDurationMs: 0,
          sourceDurationMs: 6000000,
        ),
        1800000,
      );
    });
  });

  group('thresholds are arguments, not magic numbers', () {
    test('no elapsed time substitutes for allowReset', () {
      expect(
        progressToPersist(
          positionMs: 5000,
          durationMs: 8884125,
          expectedStartMs: 67589,
          storedMs: 67589,
          elapsedSinceOpenMs: 3600000,
        ),
        isNull,
      );
    });

    test('a wider tolerance accepts the short read', () {
      expect(
        progressToPersist(
          positionMs: 60000,
          durationMs: 8884125,
          expectedStartMs: 67589,
          elapsedSinceOpenMs: 3000,
          tolerance: const Duration(seconds: 10),
        ),
        60000,
      );
    });
  });
}
