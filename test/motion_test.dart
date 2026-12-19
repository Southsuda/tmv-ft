import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/core/settings_service.dart';
import 'package:tmovies_flutter/shared/motion.dart';

void main() {
  group('AppMotion & Reduced animations', () {
    testWidgets('AppMotion.of respects MediaQuery.disableAnimations', (tester) async {
      late bool normalReduced;
      late Duration normalDuration;
      late bool disabledReduced;
      late Duration disabledDuration;

      await tester.pumpWidget(
        MaterialApp(
          home: Column(
            children: [
              Builder(
                builder: (context) {
                  normalReduced = AppMotion.isReduced(context);
                  normalDuration = AppMotion.of(context, AppMotion.medium);
                  return const SizedBox.shrink();
                },
              ),
              MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: Builder(
                  builder: (context) {
                    disabledReduced = AppMotion.isReduced(context);
                    disabledDuration = AppMotion.of(context, AppMotion.medium);
                    return const SizedBox.shrink();
                  },
                ),
              ),
            ],
          ),
        ),
      );

      expect(normalReduced, isFalse);
      expect(normalDuration, AppMotion.medium);
      expect(disabledReduced, isTrue);
      expect(disabledDuration, Duration.zero);
    });

    testWidgets('TactileScale scales on press and stays 1.0 under reduced motion', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Center(
              child: TactileScale(
                pressedScale: 0.94,
                child: SizedBox(width: 100, height: 100, child: Text('Card')),
              ),
            ),
          ),
        ),
      );

      final gesture = await tester.startGesture(tester.getCenter(find.text('Card')));
      await tester.pump();
      final scaledDown = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
      expect(scaledDown.scale, 0.94);

      await gesture.up();
      await tester.pumpAndSettle();
      final restored = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
      expect(restored.scale, 1.0);

      // Under disableAnimations: scale stays 1.0 on press.
      await tester.pumpWidget(
        const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: Center(
                child: TactileScale(
                  pressedScale: 0.94,
                  child: SizedBox(width: 100, height: 100, child: Text('Card')),
                ),
              ),
            ),
          ),
        ),
      );

      final g2 = await tester.startGesture(tester.getCenter(find.text('Card')));
      await tester.pump();
      final noScale = tester.widget<AnimatedScale>(find.byType(AnimatedScale));
      expect(noScale.scale, 1.0);
      await g2.up();
    });

    testWidgets('MotionEntrance and CrossSlideSwitcher render cleanly under normal and reduced motion', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                MotionEntrance(
                  delay: Duration(milliseconds: 50),
                  child: Text('Entrance'),
                ),
                CrossSlideSwitcher(
                  child: Text('View A', key: ValueKey('A')),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Entrance'), findsOneWidget);
      expect(find.text('View A'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Entrance'), findsOneWidget);

      await tester.pumpWidget(
        const MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: true),
            child: Scaffold(
              body: CrossSlideSwitcher(
                child: Text('View B', key: ValueKey('B')),
              ),
            ),
          ),
        ),
      );
      expect(find.text('View B'), findsOneWidget);
    });

    test('SettingsService persists reduced_animations and PlaybackSettings.copyWith carries it', () async {
      SharedPreferences.setMockInitialValues({});
      final svc = await SettingsService.create();
      expect(svc.playback.reducedAnimations, isFalse);

      await svc.setReducedAnimations(true);
      expect(svc.playback.reducedAnimations, isTrue);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('reduced_animations'), isTrue);

      final reloaded = SettingsService(prefs);
      expect(reloaded.playback.reducedAnimations, isTrue);
      expect(
        reloaded.playback.copyWith(reducedAnimations: false).reducedAnimations,
        isFalse,
      );
    });
  });
}
