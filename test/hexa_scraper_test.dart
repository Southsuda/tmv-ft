import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/hexa_scraper.dart';

/// Captured live 2026-10-25 from `theemoviedb.hexa.su/api/tmdb/movie/27205/images`
/// after `dec-hexa`: four servers, only `alpha` is a direct HLS playlist.
const Map<String, dynamic> livePayload = {
  'sources': [
    {
      'server': 'alpha',
      'url': 'https://fuckme.dragonballzfans.xyz/d7e6a420609d3036bd3933c07c69f4ae/9fb788b13dde67d7aacebba559822950.m3u8',
    },
    {
      'server': 'delta',
      'url': 'https://shrek.dragonballzfans.xyz/proxy?data=WnllGPaQ0IeamOd',
    },
    {
      'server': 'echo',
      'url': 'https://shrek.dragonballzfans.xyz/proxy?data=BPkLHSomething',
    },
  ],
};

void main() {
  test('only the direct HLS server survives', () {
    final out = hexaSourcesFrom(livePayload);
    expect(out, hasLength(1));
    expect(out.first.provider, 'Hexa');
    expect(out.first.title, 'HLS · alpha');
    expect(out.first.url, contains('.m3u8'));
    // The CDN accepts a bare UA; no Referer is attached on purpose.
    expect(out.first.headers, isNull);
  });

  test('a JSON string payload is accepted too', () {
    final out = hexaSourcesFrom(
        '{"sources":[{"server":"alpha","url":"https://c.x/a.m3u8"}]}');
    expect(out, hasLength(1));
    expect(out.first.url, 'https://c.x/a.m3u8');
  });

  test('junk degrades to nothing rather than a broken row', () {
    expect(hexaSourcesFrom(null), isEmpty);
    expect(hexaSourcesFrom('not json'), isEmpty);
    expect(hexaSourcesFrom(<String, dynamic>{}), isEmpty);
    expect(hexaSourcesFrom({'sources': 'nope'}), isEmpty);
    expect(hexaSourcesFrom({'sources': ['junk', 42]}), isEmpty);
    expect(hexaSourcesFrom({'sources': [{'url': 'javascript:void(0)'}]}), isEmpty);
    expect(hexaSourcesFrom({'sources': [{'url': 'https://c.x/not-a-playlist.mp4'}]}),
        isEmpty);
  });

  test('endpoint constants match the published sample flow', () {
    expect(HexaScraper.cipherApi, 'https://enc-dec.app/api');
    expect(HexaScraper.mediaApi, 'https://theemoviedb.hexa.su/api/tmdb');
    expect(HexaScraper.fingerprint, 'e9136c41504646444');
  });
}
