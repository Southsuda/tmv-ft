import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/play_sources.dart';
import 'package:tmovies_flutter/services/introdb/introdb_models.dart';
import 'package:tmovies_flutter/services/introdb/skip_controller.dart';

void main() {
  final sampleSegments = MediaSegments.fromJson({
    'tvdb_id': 81189,
    'recap': [
      {'start_ms': 0, 'end_ms': 30000},
    ],
    'intro': [
      {'start_ms': 60000, 'end_ms': 90000},
    ],
    'credits': [
      {'start_ms': 2700000, 'end_ms': null},
    ],
    'preview': [
      {'start_ms': 2650000, 'end_ms': 2690000},
    ],
  });

  group('evaluateSkipSegment — 4 independent toggles', () {
    test('Prompt mode returns showPrompt for each category when active', () {
      const settings = PlaybackSettings(
        skipRecap: 'Prompt',
        skipIntro: 'Prompt',
        skipCredits: 'Prompt',
        skipPreview: 'Prompt',
      );

      final recap = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 5000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: false,
      );
      expect(recap?.kind, SkipActionKind.showPrompt);
      expect(recap?.label, 'Skip Recap');
      expect(recap?.targetMs, 30000);

      final intro = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 70000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: false,
      );
      expect(intro?.kind, SkipActionKind.showPrompt);
      expect(intro?.label, 'Skip Intro');
      expect(intro?.targetMs, 90000);

      final preview = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 2660000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: false,
      );
      expect(preview?.kind, SkipActionKind.showPrompt);
      expect(preview?.label, 'Skip Preview');
      expect(preview?.targetMs, 2690000);
    });

    test('Off mode suppresses only the disabled category while keeping others', () {
      const settings = PlaybackSettings(
        skipRecap: 'Off',
        skipIntro: 'Auto',
        skipCredits: 'Prompt',
        skipPreview: 'Off',
      );

      expect(
        evaluateSkipSegment(
          segments: sampleSegments,
          positionMs: 5000,
          durationMs: 2800000,
          settings: settings,
          dismissedSegments: const {},
          autoSkippedSegments: const {},
          hasNextEpisode: false,
        ),
        isNull,
      );

      final intro = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 70000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: false,
      );
      expect(intro?.kind, SkipActionKind.autoSeek);
      expect(intro?.targetMs, 90000);
    });

    test('Auto mode does not loop-skip if the user rewinds into an already auto-skipped segment', () {
      const settings = PlaybackSettings(skipIntro: 'Auto');
      final introSeg = sampleSegments.intro.first;

      // First entry: autoSeek
      final first = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 65000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: false,
      );
      expect(first?.kind, SkipActionKind.autoSeek);

      // User rewinds back to 65s after auto-skip: falls back to showPrompt instead of infinite seek
      final afterRewind = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 65000,
        durationMs: 2800000,
        settings: settings,
        dismissedSegments: const {},
        autoSkippedSegments: {introSeg},
        hasNextEpisode: false,
      );
      expect(afterRewind?.kind, SkipActionKind.showPrompt);
    });

    test('Dismissed segment stays hidden while playhead remains inside it', () {
      const settings = PlaybackSettings(skipIntro: 'Prompt');
      final introSeg = sampleSegments.intro.first;

      expect(
        evaluateSkipSegment(
          segments: sampleSegments,
          positionMs: 65000,
          durationMs: 2800000,
          settings: settings,
          dismissedSegments: {introSeg},
          autoSkippedSegments: const {},
          hasNextEpisode: false,
        ),
        isNull,
      );
    });

    test('End credits on TV with a next episode offers Next Episode / autoNextEpisode', () {
      const promptSettings = PlaybackSettings(skipCredits: 'Prompt');
      final promptDecision = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 2710000,
        durationMs: 2800000,
        settings: promptSettings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: true,
      );
      expect(promptDecision?.kind, SkipActionKind.showPrompt);
      expect(promptDecision?.advancesToNextEpisode, isTrue);
      expect(promptDecision?.label, 'Next Episode');

      const autoSettings = PlaybackSettings(skipCredits: 'Auto');
      final autoDecision = evaluateSkipSegment(
        segments: sampleSegments,
        positionMs: 2710000,
        durationMs: 2800000,
        settings: autoSettings,
        dismissedSegments: const {},
        autoSkippedSegments: const {},
        hasNextEpisode: true,
      );
      expect(autoDecision?.kind, SkipActionKind.autoNextEpisode);
      expect(autoDecision?.advancesToNextEpisode, isTrue);
    });
  });
}
