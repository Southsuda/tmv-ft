/// P2 unit tests: the pieces of player hardening that are pure functions —
/// source fallback order, per-source server preferences, the server override in
/// the URL contract, and the next-episode/auto-advance rules.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/play_sources.dart';
import 'package:tmovies_flutter/core/player_url_builder.dart';
import 'package:tmovies_flutter/data/models/tmdb_models.dart';
import 'package:tmovies_flutter/features/player/next_episode.dart';

Season season(int number, int episodes) =>
    Season(id: number, seasonNumber: number, episodeCount: episodes);

void main() {
  group('source fallback (nextEnabledSource)', () {
    test('Vidfast falls back to Vidcore', () {
      expect(nextEnabledSource(PlaySource.vidfast), PlaySource.vidcore);
    });

    test('the last enabled source has no fallback (Vidsuper stays disabled)', () {
      expect(nextEnabledSource(PlaySource.hexa), isNull,
          reason: 'Hexa is the last enabled source; vidsuper is NXDOMAIN');
      expect(PlaySource.vidsuper.enabled, isFalse,
          reason: 'a disabled source is never offered as a fallback');
    });

    test('only enabled sources are offered', () {
      expect(PlaySource.values.where((s) => s.enabled).map((s) => s.label), [
        'Vidfast',
        'Vidcore',
        'VixSrc',
        'VidZee',
        'VidAPI',
        'Hexa',
        'Auto',
      ]);
    });

    test('Auto is a direct source and has no embed host or servers', () {
      expect(PlaySource.auto.kind, SourceKind.direct);
      expect(PlaySource.auto.isDirect, isTrue);
      expect(PlaySource.auto.host, isEmpty);
      expect(PlayCatalog.serversFor(PlaySource.auto), isEmpty);
    });

    test('Auto is never picked as a silent fallback from a failed embed', () {
      // It plays through libmpv, not the WebView, so handing it to
      // _fallbackToNextSource would silently swap players mid-session.
      expect(nextEnabledSource(PlaySource.vidfast), PlaySource.vidcore);
      expect(nextEnabledSource(PlaySource.hexa), isNull);
      // Walking the chain must never yield Auto.
      var current = PlaySource.vidfast;
      for (var next = nextEnabledSource(current); next != null;) {
        expect(next, isNot(PlaySource.auto));
        next = nextEnabledSource(next);
      }
    });
  });

  group('web source URLs', () {
    String build(PlaySource source, String type) => PlayerUrlBuilder.build(
          itemId: 603,
          itemType: type,
          season: 2,
          episode: 5,
          settings: const PlaybackSettings(),
          sourceOverride: source,
        );

    test('each web source builds its embed page', () {
      expect(build(PlaySource.vixsrc, 'movie'), 'https://vixsrc.to/movie/603');
      expect(build(PlaySource.vixsrc, 'tv'), 'https://vixsrc.to/tv/603/2/5');
      expect(build(PlaySource.vidzee, 'movie'),
          'https://player.vidzee.wtf/embed/movie/603');
      expect(build(PlaySource.vidzee, 'tv'),
          'https://player.vidzee.wtf/embed/tv/603/2/5');
      expect(build(PlaySource.vidapi, 'movie'),
          'https://vidapi.to/embed/movie/603');
      expect(build(PlaySource.hexa, 'movie'),
          'https://hexa.su/watch/movie/603');
      expect(build(PlaySource.hexa, 'tv'), 'https://hexa.su/watch/tv/603/2/5');
    });

    test('web sources carry no query parameters of ours', () {
      expect(build(PlaySource.vixsrc, 'movie'), isNot(contains('?')));
      expect(build(PlaySource.hexa, 'tv'), isNot(contains('?')));
    });
  });

  group('source kind routing', () {
    test('PlayerUrlBuilder refuses to build a URL for a direct source', () {
      // The invariant: a direct source resolves to a raw range-served MKV, so a
      // URL here would look plausible and play nothing.
      expect(
        () => PlayerUrlBuilder.build(
          itemId: 27205,
          itemType: 'movie',
          season: 1,
          episode: 1,
          settings: const PlaybackSettings(),
          sourceOverride: PlaySource.auto,
        ),
        throwsStateError,
      );
    });

    test('the default preferredSource resolves to Auto', () {
      expect(const PlaybackSettings().source, PlaySource.auto);
      expect(const PlaybackSettings().source.kind, SourceKind.direct);
    });

    test('an unknown preferredSource still falls back to an embed source', () {
      // A stale or hand-edited pref must not strand the player on a source that
      // cannot build a URL.
      const settings = PlaybackSettings(preferredSource: 'NotASource');
      expect(settings.source, PlaySource.vidfast);
      expect(settings.source.kind, SourceKind.embed);
    });
  });

  group('per-source server preference', () {
    const settings = PlaybackSettings(
      preferredServer: 'Alpha',
      preferredVidcoreServer: 'Premiere 4K',
    );

    test('serverFor reads the right key per source', () {
      expect(PlayCatalog.serverFor(PlaySource.vidfast, settings), 'Alpha');
      expect(PlayCatalog.serverFor(PlaySource.vidcore, settings), 'Premiere 4K');
    });

    test('withServer only touches that source\'s preference', () {
      final beta = settings.withServer(PlaySource.vidfast, 'Beta');
      expect(beta.preferredServer, 'Beta');
      expect(beta.preferredVidcoreServer, 'Premiere 4K');

      final hdhub = settings.withServer(PlaySource.vidcore, 'HDHub');
      expect(hdhub.preferredVidcoreServer, 'HDHub');
      expect(hdhub.preferredServer, 'Alpha');
    });

    test('each source has servers to pick from', () {
      expect(PlayCatalog.serversFor(PlaySource.vidfast).map((s) => s.name),
          ['Alpha', 'Beta', 'Gamma', 'Delta']);
      expect(PlayCatalog.serversFor(PlaySource.vidcore).map((s) => s.name),
          ['Premiere 4K', 'HDHub']);
      expect(PlayCatalog.serversFor(PlaySource.vidsuper), isEmpty);
    });
  });

  group('server override in the URL contract', () {
    // Pinned to Vidfast: these exercise the embed URL contract, so they must
    // not inherit the app default (now 'Auto', a direct source the builder
    // refuses by design).
    const settings =
        PlaybackSettings(preferredSource: 'Vidfast', preferredServer: 'Alpha', hideServer: true);

    test('no override uses the saved preference', () {
      final url = PlayerUrlBuilder.build(
          itemId: 27205, itemType: 'movie', season: 1, episode: 1, settings: settings);
      expect(url, contains('server=Alpha'));
    });

    test('an override wins, and is stripped at "(" then encoded like Kotlin', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: settings,
        serverOverride: 'Beta (1080p)',
      );
      expect(url, contains('server=Beta'));
      expect(url, isNot(contains('1080p')));
      expect(url, contains('server=Beta&autoPlay=true'));
    });

    test('an override applies to Vidcore too (different parameter set)', () {
      final url = PlayerUrlBuilder.build(
        itemId: 1399,
        itemType: 'tv',
        season: 1,
        episode: 2,
        settings: const PlaybackSettings(preferredSource: 'Vidcore'),
        sourceOverride: PlaySource.vidcore,
        serverOverride: 'HDHub',
      );
      expect(url, startsWith('https://vidcore.net/tv/1399/1/2?'));
      expect(url, contains('server=HDHub'));
    });

    test('switching the server keeps the resume position and subtitle', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: settings,
        startAt: 123,
        serverOverride: 'Delta',
      );
      expect(url, contains('server=Delta'));
      expect(url, contains('startAt=123'));
      expect(url, contains('sub=en'));
    });
  });

  group('next episode', () {
    test('the next episode of the same season', () {
      final seasons = [season(1, 10), season(2, 8)];
      expect(nextEpisode(season: 1, episode: 3, seasons: seasons),
          const EpisodeRef(1, 4));
      expect(nextEpisode(season: 1, episode: 1, seasons: seasons),
          const EpisodeRef(1, 2));
    });

    test('the last episode of a season rolls into the next one', () {
      final seasons = [season(1, 10), season(2, 8)];
      expect(nextEpisode(season: 1, episode: 10, seasons: seasons),
          const EpisodeRef(2, 1));
    });

    test('the end of the series has no next episode', () {
      final seasons = [season(1, 10), season(2, 8)];
      expect(nextEpisode(season: 2, episode: 8, seasons: seasons), isNull);
    });

    test('specials (season 0) are skipped', () {
      final seasons = [season(0, 5), season(1, 10), season(2, 8)];
      expect(nextEpisode(season: 1, episode: 10, seasons: seasons),
          const EpisodeRef(2, 1),
          reason: 'season 0 must not be entered');
    });

    test('an unknown episode count still rolls forward to a later season', () {
      final seasons = [season(1, 0), season(2, 8)];
      expect(nextEpisode(season: 1, episode: 4, seasons: seasons),
          const EpisodeRef(2, 1));
    });

    test('missing seasons data means no advance', () {
      expect(nextEpisode(season: 1, episode: 4, seasons: const []), isNull);
    });

    test('out-of-order season lists are handled', () {
      final seasons = [season(3, 5), season(1, 2), season(2, 4)];
      expect(nextEpisode(season: 2, episode: 4, seasons: seasons),
          const EpisodeRef(3, 1));
      expect(nextEpisode(season: 3, episode: 5, seasons: seasons), isNull);
    });
  });

  group('episodeFinished rule', () {
    test('fires at 98 % of the duration, not before', () {
      expect(episodeFinished(600000, 600000), isTrue, reason: 'exactly the end');
      expect(episodeFinished(590000, 600000), isTrue, reason: '~98.3 %');
      expect(episodeFinished(580000, 600000), isFalse, reason: '96.6 % is too early');
      expect(episodeFinished(300000, 600000), isFalse, reason: 'half way');
    });

    test('needs a real duration and real progress', () {
      expect(episodeFinished(0, 0), isFalse);
      expect(episodeFinished(1000, 0), isFalse, reason: 'live streams have no duration');
      expect(episodeFinished(0, 600000), isFalse);
    });
  });
}
