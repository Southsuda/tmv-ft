import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/features/player/widgets/player_audio_subtitles_dialog.dart';
import 'package:tmovies_flutter/features/player/widgets/player_bottom_actions.dart';
import 'package:tmovies_flutter/features/player/widgets/player_brightness_slider.dart';
import 'package:tmovies_flutter/features/player/widgets/player_center_transport.dart';
import 'package:tmovies_flutter/features/player/widgets/player_episodes_sheet.dart';
import 'package:tmovies_flutter/features/player/widgets/player_speed_dialog.dart';
import 'package:tmovies_flutter/features/player/widgets/player_top_bar.dart';
import 'package:tmovies_flutter/services/introdb/introdb_models.dart';

void main() {
  group('PlayerTopBar', () {
    testWidgets('formats TV series title as S1:E1 "Pilot"', (tester) async {
      var lockedToggled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerTopBar(
                  itemType: 'tv',
                  title: 'Bones',
                  season: 1,
                  episode: 1,
                  episodeTitle: 'Pilot',
                  locked: false,
                  onBack: () {},
                  onToggleLock: () => lockedToggled = true,
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('S1:E1 "Pilot"'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.lock_open_outlined));
      expect(lockedToggled, isTrue);
    });

    testWidgets('formats Movie title cleanly', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerTopBar(
                  itemType: 'movie',
                  title: 'Get Smart',
                  locked: false,
                  onBack: () {},
                  onToggleLock: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Get Smart'), findsOneWidget);
    });

    testWidgets('shows Cast button next to Lock button when onTapCast is set',
        (tester) async {
      var castTapped = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerTopBar(
                  itemType: 'movie',
                  title: 'Dune',
                  locked: false,
                  onBack: () {},
                  onToggleLock: () {},
                  onTapCast: () => castTapped = true,
                ),
              ],
            ),
          ),
        ),
      );

      final castIcon = find.byIcon(Icons.cast);
      final lockIcon = find.byIcon(Icons.lock_open_outlined);
      expect(castIcon, findsOneWidget);
      expect(lockIcon, findsOneWidget);
      // Cast sits immediately to the left of Lock in the top bar.
      expect(
        tester.getCenter(castIcon).dx,
        lessThan(tester.getCenter(lockIcon).dx),
      );

      await tester.tap(castIcon);
      expect(castTapped, isTrue);
    });
  });

  group('PlayerBottomControls', () {
    testWidgets('movie mode shows only Speed and Audio & Subtitles (no Clip, no Episodes, no Next Ep.)',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerBottomControls(
                  itemType: 'movie',
                  positionSeconds: 0,
                  durationSeconds: 6591, // 1:49:51
                  playbackSpeed: 1.0,
                  introSegments: MediaSegments.empty,
                  hasNextEpisode: false,
                  onScrubChanged: (_) {},
                  onScrubEnd: (_) {},
                  onTapSpeed: () {},
                  onTapAudioSubtitles: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Speed (1x)'), findsOneWidget);
      expect(find.text('Audio & Subtitles'), findsOneWidget);
      expect(find.text('Episodes'), findsNothing);
      expect(find.text('Next Ep.'), findsNothing);
      expect(find.text('Clip'), findsNothing);
      expect(find.text('1:49:51'), findsOneWidget);
    });

    testWidgets('series mode shows Speed, Episodes, Audio & Subtitles, and Next Ep.',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerBottomControls(
                  itemType: 'tv',
                  positionSeconds: 0,
                  durationSeconds: 2648, // 44:08
                  playbackSpeed: 1.0,
                  introSegments: MediaSegments.empty,
                  hasNextEpisode: true,
                  onScrubChanged: (_) {},
                  onScrubEnd: (_) {},
                  onTapSpeed: () {},
                  onTapEpisodes: () {},
                  onTapAudioSubtitles: () {},
                  onTapNextEpisode: () {},
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.text('Speed (1x)'), findsOneWidget);
      expect(find.text('Episodes'), findsOneWidget);
      expect(find.text('Audio & Subtitles'), findsOneWidget);
      expect(find.text('Next Ep.'), findsOneWidget);
      expect(find.text('Clip'), findsNothing);
      expect(find.text('44:08'), findsOneWidget);
    });
  });

  group('PlayerSpeedSheet', () {
    testWidgets('renders 5 speed stops with Normal label under 1x and updates speed',
        (tester) async {
      double? selectedSpeed;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: PlayerSpeedSheet(
              initialSpeed: 1.0,
              onSpeedChanged: (s) => selectedSpeed = s,
            ),
          ),
        ),
      );

      expect(find.text('0.5x'), findsOneWidget);
      expect(find.text('0.75x'), findsOneWidget);
      expect(find.text('1x'), findsOneWidget);
      expect(find.text('Normal'), findsOneWidget);
      expect(find.text('1.25x'), findsOneWidget);
      expect(find.text('1.5x'), findsOneWidget);

      await tester.tap(find.text('1.25x'));
      await tester.pumpAndSettle();
      expect(selectedSpeed, 1.25);
    });
  });

  group('PlayerAudioSubtitlesDialog pause/resume lifecycle', () {
    testWidgets('pauses video on open and resumes video on Cancel or Apply',
        (tester) async {
      var pauseCalls = 0;
      var resumeCalls = 0;
      AudioSubtitlesSelection? selection;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  selection = await PlayerAudioSubtitlesDialog.show(
                    context,
                    audioOptions: const [
                      TrackOption(id: 'en', label: 'English [Original]'),
                    ],
                    initialAudioId: 'en',
                    subtitleOptions: const [
                      TrackOption(id: 'en_cc', label: 'English (CC)'),
                      TrackOption(id: 'id', label: 'Indonesian'),
                    ],
                    initialSubtitleId: 'en_cc',
                    onPause: () => pauseCalls++,
                    onResume: () => resumeCalls++,
                  );
                },
                child: const Text('Open Subtitles'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Subtitles'));
      await tester.pumpAndSettle();

      expect(pauseCalls, 1);
      expect(resumeCalls, 0);
      expect(find.text('Audio'), findsOneWidget);
      expect(find.text('Subtitles'), findsOneWidget);
      expect(find.text('English [Original]'), findsOneWidget);
      expect(find.text('Indonesian'), findsOneWidget);

      // Select Indonesian and tap Apply
      await tester.tap(find.text('Indonesian'));
      await tester.pump();
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();

      expect(resumeCalls, 1);
      expect(selection?.subtitleId, 'id');
    });
  });

  group('PlayerEpisodesSheet pause/resume lifecycle', () {
    testWidgets('pauses video on open and resumes video when leaving without changing episode',
        (tester) async {
      var pauseCalls = 0;
      var resumeCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => ElevatedButton(
                onPressed: () async {
                  await PlayerEpisodesSheet.show(
                    context,
                    seasons: [
                      Season(id: 1, seasonNumber: 1, name: 'Season 1', episodeCount: 2),
                    ],
                    currentSeason: 1,
                    currentEpisode: 1,
                    loadSeasonDetails: (_) async => SeasonDetails(
                      id: 1,
                      seasonNumber: 1,
                      episodes: [
                        Episode(
                          id: 10,
                          episodeNumber: 1,
                          name: 'Pilot',
                          runtime: 44,
                          overview: 'Forensic anthropologist Dr. Brennan teams up with FBI agent Booth.',
                        ),
                      ],
                    ),
                    onPause: () => pauseCalls++,
                    onResume: () => resumeCalls++,
                  );
                },
                child: const Text('Open Episodes'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Episodes'));
      await tester.pumpAndSettle();

      expect(pauseCalls, 1);
      expect(resumeCalls, 0);
      expect(find.text('1. Pilot'), findsOneWidget);
      expect(find.text('44m'), findsOneWidget);

      // Leave episode selector via Back arrow
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();

      expect(resumeCalls, 1);
    });
  });

  group('PlayerBrightnessSlider & PlayerCenterTransport', () {
    testWidgets('renders brightness slider and center transport', (tester) async {
      var brightness = 0.5;
      var rewound = false;
      var toggled = false;
      var forwarded = false;

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                PlayerBrightnessSlider(
                  brightness: brightness,
                  onChanged: (v) => brightness = v,
                ),
                PlayerCenterTransport(
                  playing: false,
                  onRewind: () => rewound = true,
                  onTogglePlay: () => toggled = true,
                  onForward: () => forwarded = true,
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byIcon(Icons.replay_10_rounded));
      await tester.tap(find.byIcon(Icons.play_arrow_rounded));
      await tester.tap(find.byIcon(Icons.forward_10_rounded));

      expect(rewound, isTrue);
      expect(toggled, isTrue);
      expect(forwarded, isTrue);
    });
  });
}
