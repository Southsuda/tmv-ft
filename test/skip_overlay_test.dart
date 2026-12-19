import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/features/player/skip_segment_button.dart';
import 'package:tmovies_flutter/services/introdb/introdb_models.dart';
import 'package:tmovies_flutter/services/introdb/skip_controller.dart';

void main() {
  group('SkipSegmentOverlay & TvSkipPromptBanner', () {
    const introDecision = SkipDecision(
      kind: SkipActionKind.showPrompt,
      segment: SkipSegment(
        type: SegmentType.intro,
        rawStartMs: 10000,
        rawEndMs: 40000,
      ),
      targetMs: 40000,
    );

    testWidgets('phone pill renders even when transport UI is hidden and invokes onSkip / onDismiss', (tester) async {
      var skipped = 0;
      var dismissed = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                SkipSegmentOverlay(
                  decision: introDecision,
                  uiVisible: false,
                  onSkip: () => skipped++,
                  onDismiss: () => dismissed++,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Skip Intro'), findsOneWidget);
      await tester.tap(find.byKey(const Key('skip-segment-button')));
      await tester.pumpAndSettle();
      expect(skipped, 1);

      await tester.tap(find.byKey(const Key('dismiss-skip-segment-button')));
      await tester.pumpAndSettle();
      expect(dismissed, 1);
    });

    testWidgets('TV skip prompt banner shows when OSD is hidden and hides when OSD opens', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                TvSkipPromptBanner(
                  decision: introDecision,
                  osdVisible: false,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv-skip-prompt-banner')), findsOneWidget);
      expect(find.text('Skip Intro'), findsOneWidget);
      expect(find.text('OK'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                TvSkipPromptBanner(
                  decision: introDecision,
                  osdVisible: true,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('tv-skip-prompt-banner')), findsNothing);
    });
  });
}
