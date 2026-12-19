import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/rivestream_scraper.dart';

const _referer = 'https://www.rivestream.app/watch?type=movie&id=603';

void main() {
  test('parses sources out of the provider envelope', () {
    final found = parseRiveSources('primevids', {
      'data': {
        'sources': [
          {
            'quality': 'dcloud',
            'url': 'https://cdn2.fastcloud.live/movie/x/bigtits.m3u8',
            'source': 'PrimeVids',
            'format': 'hls',
          },
          {
            'quality': '4K HDR',
            'url': 'https://proxy.valhallastream.com/m3u8?url=abc',
            'source': 'Vanguard',
          },
        ],
      },
    }, _referer);

    expect(found, hasLength(2));
    // Source name identical to the provider is not repeated in the title.
    expect(found[0].title, 'dcloud');
    expect(found[0].provider, 'Rive · PrimeVids');
    expect(found[1].title, '4K HDR · Vanguard');
    expect(found[1].url, contains('m3u8'));
    // Every source carries the title's watch-page referer.
    expect(found[0].headers?['Referer'], _referer);
    expect(found[1].headers?['Referer'], _referer);
  });

  test('drops entries that are not playable links', () {
    final found = parseRiveSources('mirage', {
      'data': {
        'sources': [
          {'quality': '1080p', 'url': 'javascript:void(0)'},
          {'quality': '1080p', 'url': ''},
          {'quality': '1080p', 'url': 'https://cdn.test/page.html'},
          'junk',
          {'quality': '720p', 'url': 'https://cdn.test/a.mp4', 'format': 'mp4'},
        ],
      },
    }, _referer);

    expect(found, hasLength(1));
    expect(found.single.title, '720p');
  });

  test('an empty provider answer is empty, not an error', () {
    expect(parseRiveSources('apogee', {'data': null}, _referer), isEmpty);
    expect(parseRiveSources('apogee', null, _referer), isEmpty);
    expect(parseRiveSources('apogee', {'data': {}}, _referer), isEmpty);
  });

  group('riveSecretKey', () {
    test('null id is the static provider-list key', () {
      expect(riveSecretKey(null), 'rive');
    });

    test('tmdb id is stable and base64', () {
      final a = riveSecretKey('603');
      final b = riveSecretKey('603');
      expect(a, isNotEmpty);
      expect(a, b);
      // Base64 of 8 hex chars.
      expect(a.length, 12);
      expect(riveSecretKey('1396'), isNot(equals(a)));
    });

    test('non-numeric ids hash without throwing', () {
      final k = riveSecretKey('tt0133093');
      expect(k, isNotEmpty);
      expect(k, riveSecretKey('tt0133093'));
    });
  });
}
