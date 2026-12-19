/// P3 unit tests: the shared-Realtime-Database wire format.
///
/// These values are what the shipping Android app (`SyncRepository.kt`) and the
/// web app read, so the field names, the seconds/milliseconds units and the
/// colour mapping are all pinned here.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/sync/sync_payloads.dart';

void main() {
  group('watchlist payload', () {
    test('matches the Kotlin field names', () {
      final p = watchlistPayload(
        mediaType: 'movie',
        title: 'Inception',
        posterPath: '/9gk.jpg',
        voteAverage: 8.4,
        releaseYear: '2010',
        addedAt: 1700000000000,
      );
      expect(p.keys.toSet(),
          {'type', 'title', 'posterPath', 'voteAverage', 'releaseYear', 'addedAt'});
      expect(p['type'], 'movie');
      expect(p['title'], 'Inception');
      expect(p['posterPath'], '/9gk.jpg');
      expect(p['voteAverage'], 8.4);
      expect(p['releaseYear'], '2010');
      expect(p['addedAt'], 1700000000000);
    });

    test('a missing poster stays null and does not drop the key', () {
      final p = watchlistPayload(
          mediaType: 'tv', title: 'Show', addedAt: 1);
      expect(p.containsKey('posterPath'), isTrue);
      expect(p['posterPath'], isNull);
    });
  });

  group('progress payload (the web app reads seconds)', () {
    test('converts ms -> s and floors duration at 1', () {
      final p = progressPayload(
        mediaType: 'tv',
        title: 'Game of Thrones',
        posterPath: '/got.jpg',
        updatedAt: 1700000000000,
        progressMs: 1234567,
        durationMs: 3266000,
        season: 2,
        episode: 9,
        episodeTitle: 'Blackwater',
      );
      expect(p['progress'], 1234);
      expect(p['duration'], 3266);
      expect(p['season'], 2);
      expect(p['episode'], 9);
      expect(p['episodeTitle'], 'Blackwater');
      expect(p['timestamp'], 1700000000000);
      expect(p['type'], 'tv');
    });

    test('a zero-length item still reports duration 1 (Kotlin coerceAtLeast(1))', () {
      final p = progressPayload(
        mediaType: 'movie',
        title: 'X',
        updatedAt: 5,
        progressMs: 0,
        durationMs: 0,
      );
      expect(p['progress'], 0);
      expect(p['duration'], 1);
    });

    test('movies omit season/episode/episodeTitle entirely', () {
      final p = progressPayload(
        mediaType: 'movie',
        title: 'Inception',
        updatedAt: 5,
        progressMs: 1000,
        durationMs: 600000,
      );
      expect(p.containsKey('season'), isFalse);
      expect(p.containsKey('episode'), isFalse);
      expect(p.containsKey('episodeTitle'), isFalse);
    });
  });

  group('cloud units are normalised like the Kotlin pull', () {
    test('zero stays zero (means "no progress")', () {
      expect(cloudProgressToMs(0, isTv: true), 0);
      expect(cloudProgressToMs(null, isTv: false), 0);
    });

    test('values >= 100000 are already milliseconds', () {
      expect(cloudProgressToMs(1234567, isTv: true), 1234567);
      expect(cloudProgressToMs(3266000, isTv: false), 3266000);
    });

    test('TV values under 100000 are seconds', () {
      expect(cloudProgressToMs(1234, isTv: true), 1234000);
      expect(cloudProgressToMs(99999, isTv: true), 99999000);
    });

    test('movie values under 600 are minutes (legacy), otherwise seconds', () {
      expect(cloudProgressToMs(86, isTv: false), 5160000); // 86 minutes
      expect(cloudProgressToMs(599, isTv: false), 35940000);
      expect(cloudProgressToMs(600, isTv: false), 600000); // 600 seconds
      expect(cloudProgressToMs(7268, isTv: false), 7268000);
    });
  });

  group('downloading documents', () {
    test('parses a watchlist row as RTDB returns it', () {
      final item = parseCloudWatchlistItem('27205', {
        'type': 'movie',
        'title': 'Inception',
        'posterPath': '/9gk.jpg',
        'voteAverage': 8.4,
        'releaseYear': '2010',
        'addedAt': 1700000000000,
      })!;
      expect(item.tmdbId, 27205);
      expect(item.mediaType, 'movie');
      expect(item.title, 'Inception');
      expect(item.voteAverage, 8.4);
      expect(item.needsHydration, isFalse);
    });

    test('a blank title is flagged for TMDB hydration', () {
      final item = parseCloudWatchlistItem('603', {'type': 'movie', 'title': ''})!;
      expect(item.needsHydration, isTrue);
    });

    test('a non-numeric key is not an item', () {
      expect(parseCloudWatchlistItem('latest', {'type': 'movie'}), isNull);
    });

    test('parses a TV progress row and keeps its units straight', () {
      final item = parseCloudProgressItem('1399', {
        'type': 'tv',
        'title': 'Game of Thrones',
        'season': 2,
        'episode': 9,
        'episodeTitle': 'Blackwater',
        'progress': 1234,
        'duration': 3266,
        'timestamp': 1700000000000,
      })!;
      expect(item.season, 2);
      expect(item.episode, 9);
      expect(item.episodeTitle, 'Blackwater');
      expect(item.progressMs, 1234000);
      expect(item.durationMs, 3266000);
      expect(item.needsEpisodeTitle, isFalse);
    });

    test('a movie row ignores stray season/episode fields', () {
      final item = parseCloudProgressItem('27205', {
        'type': 'movie',
        'title': 'Inception',
        'season': 1,
        'episode': 4,
        'progress': 7268,
        'duration': 8880,
      })!;
      expect(item.season, isNull, reason: 'season only applies to TV');
      expect(item.episode, isNull);
    });

    test('a TV row without an episode title asks for one', () {
      final item = parseCloudProgressItem('1399', {
        'type': 'tv',
        'title': 'Game of Thrones',
        'season': 2,
        'episode': 9,
        'progress': 10,
        'duration': 100,
      })!;
      expect(item.needsEpisodeTitle, isTrue);
    });
  });

  group('profiles', () {
    test('payload maps the Android colour back to the web name', () {
      expect(profilePayload(name: 'Main', avatarColor: 0xFFE50914, createdAt: 7),
          {'name': 'Main', 'color': 'color-1', 'createdAt': 7});
      expect(
          profilePayload(name: 'Kids', avatarColor: 0xFF00BA71, createdAt: 7)['color'],
          'color-3');
    });

    test('colour mapping round-trips and defaults safely', () {
      for (final entry in kWebProfileColors.entries) {
        expect(androidColorToWeb(webColorToAndroid(entry.key)), entry.key);
      }
      expect(webColorToAndroid('color-9'), 0xFFE50914);
      expect(webColorToAndroid(null), 0xFFE50914);
      expect(androidColorToWeb(0x123456), 'color-1');
    });

    test('parses a profile document, defaulting colour and name', () {
      final p = parseCloudProfile('abc', {'name': 'Main'}, ownerId: 'uid1')!;
      expect(p.id, 'abc');
      expect(p.name, 'Main');
      expect(p.avatarColor, webColorToAndroid('color-1'));

      final fallback = parseCloudProfile('abc', {'color': 'color-4'}, ownerId: 'uid1')!;
      expect(fallback.name, 'Profile');
      expect(fallback.avatarColor, webColorToAndroid('color-4'));
    });
  });

  group('owner id rule (Kotlin AuthManager parity)', () {
    test('a real account owns its own uid', () {
      expect(ownerIdForUser(uid: 'abc123', isAnonymous: false), 'abc123');
    });

    test('an anonymous session maps to "admin" — the rule is ported as-is', () {
      expect(ownerIdForUser(uid: 'anon9', isAnonymous: true), 'admin');
    });

    test('signed out has no owner', () {
      expect(ownerIdForUser(uid: null, isAnonymous: false), isNull);
    });
  });

  group('progress unit round trip', () {
    test('our own payload reads back as seconds, even under 600 s', () {
      // 5 minutes into a 1-hour movie: the legacy heuristic would have read
      // this as 5 *minutes* → 300 minutes.
      final payload = progressPayload(
        mediaType: 'movie',
        title: 'Short Watch',
        updatedAt: 1700000000000,
        progressMs: 300000,
        durationMs: 3600000,
      );
      expect(payload['progressUnit'], 's');
      expect(payload['progress'], 300);

      final parsed = parseCloudProgressItem('42', payload)!;
      expect(parsed.progressMs, 300000);
      expect(parsed.durationMs, 3600000);
      expect(parsed.updatedAt, 1700000000000);
    });

    test('a sub-second playhead survives the cloud round trip exactly', () {
      // 37.930 s: seconds alone would come back as 37.000 s and the resume
      // would land 930 ms early.
      final payload = progressPayload(
        mediaType: 'movie',
        title: 'The Fifth Element',
        updatedAt: 1700000000000,
        progressMs: 37930,
        durationMs: 7555505,
      );
      expect(payload['progress'], 37);
      expect(payload['progressMs'], 37930);

      final parsed = parseCloudProgressItem('18', payload)!;
      expect(parsed.progressMs, 37930);
      expect(parsed.durationMs, 7555505);
    });

    test('legacy rows without the marker keep the minutes heuristic', () {
      final parsed = parseCloudProgressItem('42', {
        'type': 'movie',
        'title': 'Legacy',
        'progress': 5,
        'duration': 100,
        'timestamp': 1700000000000,
      })!;
      expect(parsed.progressMs, 5 * 60000);
      expect(parsed.durationMs, 100 * 60000);
    });

    test('web movie rows with seconds duration treat small progress as seconds', () {
      final parsed = parseCloudProgressItem('1098006', {
        'type': 'movie',
        'progress': 57,
        'duration': 7560,
        'timestamp': 1797233849465,
      })!;
      expect(parsed.progressMs, 57000);
      expect(parsed.durationMs, 7560000);
    });

    test('stale progressMs/durationMs is ignored when another device updated progress/duration', () {
      final parsed = parseCloudProgressItem('453405', {
        'type': 'movie',
        'progress': 4389,
        'progressMs': 144915,
        'duration': 7023,
        'durationMs': 7020931,
        'progressUnit': 's',
        'timestamp': 1797258000000,
      })!;
      expect(parsed.progressMs, 4389000);
      expect(parsed.durationMs, 7023000);
    });

    test('TV values stay seconds with or without the marker', () {
      final withMarker = parseCloudProgressItem('7', {
        'type': 'tv',
        'title': 'Show',
        'progress': 300,
        'duration': 1800,
        'timestamp': 1700000000000,
        'progressUnit': 's',
      })!;
      expect(withMarker.progressMs, 300000);
      expect(withMarker.durationMs, 1800000);

      final legacy = parseCloudProgressItem('7', {
        'type': 'tv',
        'title': 'Show',
        'progress': 300,
        'duration': 1800,
        'timestamp': 1700000000000,
      })!;
      expect(legacy.progressMs, 300000);
      expect(legacy.durationMs, 1800000);
    });
  });

  group('cloudProgressWins (newest-wins pull merge)', () {
    test('cloud wins when there is no local row', () {
      expect(cloudProgressWins(cloudUpdatedAt: 100), isTrue);
    });

    test('cloud wins when it is newer, or exactly as new', () {
      expect(cloudProgressWins(cloudUpdatedAt: 200, localUpdatedAt: 100), isTrue);
      expect(cloudProgressWins(cloudUpdatedAt: 100, localUpdatedAt: 100), isTrue);
    });

    test('a stale cloud row never overwrites newer local progress', () {
      // The Fountain of Youth case: local progress at 57 minutes, cloud
      // snapshot still holding the 57-second upload from early in the session.
      expect(cloudProgressWins(cloudUpdatedAt: 100, localUpdatedAt: 200), isFalse);
    });
  });
}
