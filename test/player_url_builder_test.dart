/// Golden-URL tests for the player contract — the one piece of this app that is
/// a pure function of settings, and therefore the one piece that can be pinned
/// down against the Kotlin behaviour exactly.
///
/// Expected strings are built from `PlayerViewModel.streamUrl` (see
/// FLUTTER_PLAN_MOVIES_TV.md §2C).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/play_sources.dart';
import 'package:tmovies_flutter/core/player_url_builder.dart';

void main() {
  // Pinned to Vidfast explicitly. These are the *embed* URL contract, so they
  // must not inherit whatever the app default happens to be. The default is now
  // 'Auto', a direct source the builder deliberately refuses by design.
  const defaults = PlaybackSettings(preferredSource: 'Vidfast');

  group('vidfast', () {
    test('movie URL matches the app contract', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults,
      );
      expect(
        url,
        'https://vidfast.pro/movie/27205?server=Alpha&autoPlay=true&title=true'
        '&hideServer=true&fullscreenButton=false&nextButton=true&autoNext=true'
        '&theme=E50914&sub=en&startAt=0',
      );
    });

    test('tv URL carries season and episode in the path', () {
      final url = PlayerUrlBuilder.build(
        itemId: 1396,
        itemType: 'tv',
        season: 5,
        episode: 14,
        settings: defaults,
      );
      expect(url.startsWith('https://vidfast.pro/tv/1396/5/14?'), isTrue);
    });

    test('resume position lands in startAt', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults,
        startAt: 1234,
      );
      expect(url.endsWith('&startAt=1234'), isTrue);
    });

    test('subtitle None omits the parameter entirely', () {
      final url = PlayerUrlBuilder.build(
        itemId: 1,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults.copyWith(subtitleLang: 'None'),
      );
      expect(url.contains('&sub='), isFalse);
    });

    test('non-English subtitle languages map to their codes', () {
      for (final entry in {
        'Spanish': 'es',
        'Russian': 'ru',
        'Hindi': 'hi',
        'French': 'fr',
        'Portuguese': 'pt',
      }.entries) {
        final url = PlayerUrlBuilder.build(
          itemId: 1,
          itemType: 'movie',
          season: 1,
          episode: 1,
          settings: defaults.copyWith(subtitleLang: entry.key),
        );
        expect(url.contains('&sub=${entry.value}&'), isTrue,
            reason: '${entry.key} should map to ${entry.value}');
      }
    });

    test('boolean settings are reflected', () {
      final url = PlayerUrlBuilder.build(
        itemId: 9,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults.copyWith(
          autoplay: false,
          showTitle: false,
          hideServer: false,
          nextButton: false,
          autoNext: false,
        ),
      );
      expect(url.contains('&autoPlay=false'), isTrue);
      expect(url.contains('&title=false'), isTrue);
      expect(url.contains('&hideServer=false'), isTrue);
      expect(url.contains('&nextButton=false'), isTrue);
      expect(url.contains('&autoNext=false'), isTrue);
    });
  });

  group('vidcore', () {
    test('uses its own server name and host', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults.copyWith(preferredSource: 'Vidcore'),
      );
      expect(url.startsWith('https://vidcore.net/movie/27205?'), isTrue);
      // "Premiere 4K" must be URL-encoded, and the space becomes '+' as in Kotlin's URLEncoder
      expect(url.contains('server=Premiere+4K'), isTrue);
    });

    test('server name is stripped at the "(" before encoding', () {
      final url = PlayerUrlBuilder.build(
        itemId: 1,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults.copyWith(preferredServer: 'Alpha (1080p)'),
      );
      expect(url.contains('server=Alpha&'), isTrue);
    });
  });

  group('vidsuper (dead host, kept for parity)', () {
    test('uses its own parameter set and no sub param', () {
      final url = PlayerUrlBuilder.build(
        itemId: 27205,
        itemType: 'movie',
        season: 1,
        episode: 1,
        settings: defaults.copyWith(preferredSource: 'Vidsuper', subtitleLang: 'Spanish'),
        startAt: 60,
      );
      expect(url.startsWith('https://vidsuper.net/movie/27205?'), isTrue);
      expect(url.contains('&progress=60'), isTrue);
      expect(url.contains('&startAt='), isFalse);
      expect(url.contains('&sub='), isFalse);
      expect(url.contains('episodeSelector=true'), isTrue);
    });
  });

  group('source catalog', () {
    test('only live sources are enabled', () {
      expect(PlaySource.vidfast.enabled, isTrue);
      expect(PlaySource.vidcore.enabled, isTrue);
      expect(PlaySource.vidsuper.enabled, isFalse);
    });

    test('unknown preferredSource falls back to Vidfast', () {
      const s = PlaybackSettings(preferredSource: 'Nonsense');
      expect(s.source, PlaySource.vidfast);
    });

    test('subtitle code defaults to en for unknown languages', () {
      const s = PlaybackSettings(subtitleLang: 'Klingon');
      expect(s.subCode, 'en');
    });
  });
}
