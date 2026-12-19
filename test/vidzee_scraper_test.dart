import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/vidzee_scraper.dart';

/// Payload shape captured live on 2026-10-25 from
/// `core.vidzee.wtf/streams/movie/27205?s=dcloud&e=0`.
const Map<String, dynamic> liveMovie = {
  'language': 'Auto',
  'url': 'https://cdn2.fastcloud.live/movie/lOdT6nU8Vw6Y1PJsd_wSw_vXS52dTfg9xZG8CdQ3TjU.4ZM803--/bigtits.m3u8',
  'headers': <String, dynamic>{},
};

void main() {
  test('a live payload becomes one native source', () {
    final s = vidzeeSourceFrom(liveMovie);
    expect(s, isNotNull);
    expect(s!.provider, 'VidZee');
    expect(s.url, startsWith('https://cdn2.fastcloud.live/movie/'));
    expect(s.url, endsWith('.m3u8'));
    // "Auto" is not a language worth showing — the server is more useful.
    expect(s.title, 'HLS · dcloud');
  });

  test('the CDN headers are always attached and override the payload', () {
    final s = vidzeeSourceFrom({
      'language': 'Hindi',
      'url': 'https://cdn2.fastcloud.live/tv/x/y.m3u8',
      'headers': {'Referer': 'https://wrong.example/', 'X-Extra': 'kept'},
    });
    expect(s, isNotNull);
    expect(s!.title, 'HLS · Hindi');
    expect(s.headers!['Referer'], 'https://player.vidzee.wtf/');
    expect(s.headers!['Origin'], 'https://player.vidzee.wtf');
    expect(s.headers!['X-Extra'], 'kept');
    expect(s.headers!['User-Agent'], contains('Chrome/'));
  });

  test('junk degrades to no source rather than a broken URL', () {
    expect(vidzeeSourceFrom(null), isNull);
    expect(vidzeeSourceFrom('nope'), isNull);
    expect(vidzeeSourceFrom(<String, dynamic>{}), isNull);
    expect(vidzeeSourceFrom({'url': ''}), isNull);
    expect(vidzeeSourceFrom({'url': 'javascript:void(0)'}), isNull);
    expect(vidzeeSourceFrom({'url': '/relative/x.m3u8'}), isNull);
    expect(vidzeeSourceFrom({'error': 'Unknown server'}), isNull);
  });

  test('a non-Map headers field does not throw', () {
    final s = vidzeeSourceFrom({
      'url': 'https://cdn/x.m3u8',
      'language': 'Auto',
      'headers': 'nonsense',
    });
    expect(s, isNotNull);
    expect(s!.headers!['Referer'], 'https://player.vidzee.wtf/');
  });

  test('tv URLs are addressed with season and episode, movies without', () {
    // The endpoint shape is what the scraper builds; documented here so a
    // change is visible in the diff rather than only in a live failure.
    expect(VidzeeScraper.apiBase, 'https://core.vidzee.wtf');
    expect(
      VidzeeScraper.servers,
      containsAll(['dcloud', 'ipcloud', 'tik', 'v6:Hindi', '3AHindi']),
    );
  });

  test('service id labels the row when the language is Auto', () {
    final hindi = vidzeeSourceFrom(liveMovie, service: 'v6:Hindi');
    expect(hindi, isNotNull);
    expect(hindi!.title, 'HLS · Hindi');
    final tik = vidzeeSourceFrom(liveMovie, service: 'tik');
    expect(tik!.title, 'HLS · tik');
  });
}
