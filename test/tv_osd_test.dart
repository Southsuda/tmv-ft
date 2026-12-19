import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/tv_osd_keys.dart';
import 'package:tmovies_flutter/features/player/tv_player_osd.dart';

/// The TV player's contract, tested as a table plus a small widget harness.
///
/// A television cannot be driven by a unit test, but the *decisions* can be:
/// which key maps to which command, what the OSD renders, and that the key layer
/// actually invokes the callbacks it advertises.
void main() {
  group('resolveOsdKey', () {
    test('OK reveals the OSD when it is closed, and toggles when it is open', () {
      expect(resolveOsdKey(LogicalKeyboardKey.select, osdVisible: false),
          TvOsdCommand.showOsd);
      expect(resolveOsdKey(LogicalKeyboardKey.select, osdVisible: true),
          TvOsdCommand.togglePlayPause);
      expect(resolveOsdKey(LogicalKeyboardKey.enter, osdVisible: true),
          TvOsdCommand.togglePlayPause);
    });

    test('OK skips segment when OSD is closed and skipActive is true', () {
      expect(
        resolveOsdKey(
          LogicalKeyboardKey.select,
          osdVisible: false,
          skipActive: true,
        ),
        TvOsdCommand.skipSegment,
      );
      expect(
        resolveOsdKey(
          LogicalKeyboardKey.enter,
          osdVisible: false,
          skipActive: true,
        ),
        TvOsdCommand.skipSegment,
      );
      // When OSD is open, OK activates the focused button / toggles play-pause
      expect(
        resolveOsdKey(
          LogicalKeyboardKey.select,
          osdVisible: true,
          skipActive: true,
        ),
        TvOsdCommand.togglePlayPause,
      );
    });

    test('LEFT/RIGHT always seek, OSD or not', () {
      for (final visible in [true, false]) {
        expect(resolveOsdKey(LogicalKeyboardKey.arrowLeft, osdVisible: visible),
            TvOsdCommand.seekBackward);
        expect(resolveOsdKey(LogicalKeyboardKey.arrowRight, osdVisible: visible),
            TvOsdCommand.seekForward);
      }
    });

    test('UP opens episodes, DOWN only reveals the OSD', () {
      expect(resolveOsdKey(LogicalKeyboardKey.arrowUp, osdVisible: false),
          TvOsdCommand.openEpisodes);
      expect(resolveOsdKey(LogicalKeyboardKey.arrowDown, osdVisible: true),
          TvOsdCommand.showOsd);
    });

    test('transport keys work without the OSD', () {
      expect(resolveOsdKey(LogicalKeyboardKey.mediaPlayPause, osdVisible: false),
          TvOsdCommand.togglePlayPause);
      expect(resolveOsdKey(LogicalKeyboardKey.mediaPlay, osdVisible: false),
          TvOsdCommand.mediaPlay);
      expect(resolveOsdKey(LogicalKeyboardKey.mediaPause, osdVisible: false),
          TvOsdCommand.mediaPause);
      expect(resolveOsdKey(LogicalKeyboardKey.mediaRewind, osdVisible: false),
          TvOsdCommand.seekBackward);
      expect(resolveOsdKey(LogicalKeyboardKey.mediaFastForward,
              osdVisible: false),
          TvOsdCommand.seekForward);
    });

    test('anything else is nothing (BACK stays the screen\'s business)', () {
      for (final key in [
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.browserBack,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.keyA,
      ]) {
        expect(resolveOsdKey(key, osdVisible: true), TvOsdCommand.nothing);
      }
    });
  });

  group('TvPlayerOsd', () {
    Widget host({required bool visible, required int h, required int m,
        required int s}) {
      return MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              TvPlayerOsd(
                visible: visible,
                playing: true,
                position: Duration(hours: h, minutes: m, seconds: s),
                duration: const Duration(hours: 1, minutes: 2, seconds: 3),
                title: 'A Title',
                subtitle: 'S1:E2',
                showEpisodes: true,
                actions: TvPlayerOsdActions(
                  onPlayPause: () {},
                  onSeekBy: (_) {},
                  onEpisodes: () {},
                  onSources: () {},
                  onSubtitles: () {},
                ),
              ),
            ],
          ),
        ),
      );
    }

    testWidgets('hidden OSD renders nothing', (tester) async {
      await tester.pumpWidget(host(visible: false, h: 0, m: 0, s: 0));
      await tester.pumpAndSettle();
      expect(find.text('A Title'), findsNothing);
    });

    testWidgets('visible OSD shows the clock, title and transport',
        (tester) async {
      await tester.pumpWidget(host(visible: true, h: 0, m: 5, s: 9));
      await tester.pumpAndSettle();
      expect(find.text('A Title'), findsOneWidget);
      // 05:09 of 1:02:03 — the clock format the OCR evidence reads back.
      expect(find.textContaining('05:09'), findsOneWidget);
      expect(find.textContaining('1:02:03'), findsOneWidget);
      expect(find.text('Source'), findsOneWidget);
      expect(find.text('Subtitles'), findsOneWidget);
      // The transport buttons are icons with semantic labels (that is what
      // uiautomator and TalkBack read on a TV), not text.
      expect(find.byIcon(Icons.list_rounded), findsOneWidget);
      // The play/pause circle is the focused default.
      expect(
          FocusManager.instance.primaryFocus?.debugLabel, 'osd:play');
    });

    test('clock() formats hours only when needed', () {
      expect(TvPlayerOsd.clock(const Duration(minutes: 2, seconds: 3)), '02:03');
      expect(TvPlayerOsd.clock(const Duration(hours: 1, minutes: 2, seconds: 3)),
          '1:02:03');
      expect(TvPlayerOsd.clock(Duration.zero), '00:00');
    });
  });

  group('TvPlayerKeyLayer', () {
    testWidgets('arrow keys invoke the seek callbacks it was given',
        (tester) async {
      final seeks = <int>[];
      var toggles = 0;
      await tester.pumpWidget(MaterialApp(
        home: TvPlayerKeyLayer(
          osdVisible: false,
          onPlayPause: () => toggles++,
          onSeekBy: seeks.add,
          onShowOsd: () {},
          child: const Scaffold(backgroundColor: Colors.black),
        ),
      ));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(seeks, [10, -10]);

      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await tester.pumpAndSettle();
      expect(toggles, 1, reason: 'transport key must toggle');
    });

    testWidgets('UP opens episodes only when a handler exists', (tester) async {
      var opened = 0;
      await tester.pumpWidget(MaterialApp(
        home: TvPlayerKeyLayer(
          osdVisible: false,
          onPlayPause: () {},
          onSeekBy: (_) {},
          onShowOsd: () {},
          onEpisodes: () => opened++,
          child: const Scaffold(backgroundColor: Colors.black),
        ),
      ));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(opened, 1);
    });
  });
}
