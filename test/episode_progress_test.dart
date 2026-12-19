import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tmovies_flutter/services/episode_progress_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EpisodeProgressService', () {
    late SharedPreferences prefs;
    late EpisodeProgressService service;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      service = EpisodeProgressService(prefs);
    });

    tearDown(() {
      service.dispose();
    });

    test('saves and retrieves episode progress with accurate fraction', () async {
      const profileId = 'p1';
      const tmdbId = 1434; // Family Guy
      const season = 24;
      const episode = 2;
      const progressMs = 330000; // 5.5 min
      const durationMs = 1320000; // 22 min

      await service.saveProgress(
        profileId: profileId,
        tmdbId: tmdbId,
        season: season,
        episode: episode,
        progressMs: progressMs,
        durationMs: durationMs,
      );

      final entry = service.getProgress(
        profileId: profileId,
        tmdbId: tmdbId,
        season: season,
        episode: episode,
      );

      expect(entry, isNotNull);
      expect(entry!.season, 24);
      expect(entry.episode, 2);
      expect(entry.progressMs, 330000);
      expect(entry.durationMs, 1320000);
      expect(entry.fraction, closeTo(0.25, 0.001));

      // Check season fractions map
      final fractions = service.getSeasonFractions(
        profileId: profileId,
        tmdbId: tmdbId,
        season: season,
      );
      expect(fractions[2], closeTo(0.25, 0.001));
    });

    test('retains progress for multiple episodes in the same season', () async {
      const profileId = 'p1';
      const tmdbId = 1434;

      // Watch episode 1 to completion (95%)
      await service.saveProgress(
        profileId: profileId,
        tmdbId: tmdbId,
        season: 24,
        episode: 1,
        progressMs: 1254000,
        durationMs: 1320000,
      );

      // Watch episode 2 to 45%
      await service.saveProgress(
        profileId: profileId,
        tmdbId: tmdbId,
        season: 24,
        episode: 2,
        progressMs: 594000,
        durationMs: 1320000,
      );

      final fractions = service.getSeasonFractions(
        profileId: profileId,
        tmdbId: tmdbId,
        season: 24,
      );

      expect(fractions.length, 2);
      expect(fractions[1], closeTo(0.95, 0.001));
      expect(fractions[2], closeTo(0.45, 0.001));
      expect(fractions[3], isNull); // unplayed episode has no progress
    });

    test('imports cloud episodes correctly', () async {
      const profileId = 'p1';
      const tmdbId = 1434;

      final cloudData = {
        '24_1': {
          'season': 24,
          'episode': 1,
          'progressMs': 1200000,
          'durationMs': 1320000,
          'timestamp': 1700000000000,
        },
        '24_2': {
          'season': 24,
          'episode': 2,
          'progress': 400, // in seconds
          'duration': 1320, // in seconds
          'timestamp': 1700001000000,
        },
      };

      await service.importCloudEpisodes(
        profileId: profileId,
        tmdbId: tmdbId,
        cloudEpisodes: cloudData,
      );

      final fractions = service.getSeasonFractions(
        profileId: profileId,
        tmdbId: tmdbId,
        season: 24,
      );

      expect(fractions.length, 2);
      expect(fractions[1], closeTo(1200000 / 1320000, 0.001));
      expect(fractions[2], closeTo(400 / 1320, 0.001));
    });
  });
}
