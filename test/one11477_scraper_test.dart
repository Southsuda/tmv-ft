import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/one11477_scraper.dart';

void main() {
  test('parses direct links out of the addon response', () {
    final parsed = One11477Scraper.parseStreams({
      'streams': [
        {
          'title': 'The.Matrix.1999.REMASTERED.PROPER.1080p.BluRay.H264.AAC.mp4 '
              '[a11 2.6 GB]',
          'url': 'https://example.test/d/abc',
        },
        {
          'title': 'The.Matrix.1999.UHD.BluRay.2160p.HEVC.mkv [a11 52.9 GB]',
          'url': 'https://example.test/d/def',
        },
      ],
    });

    expect(parsed, hasLength(2));
    expect(parsed.first.provider, '111477');
    expect(parsed.first.url, 'https://example.test/d/abc');
    expect(parsed.first.title, contains('1080p'));
  });

  test('drops entries that are not playable links', () {
    final parsed = One11477Scraper.parseStreams({
      'streams': [
        {'title': 'torrent only', 'infoHash': 'abc123'},
        {'title': 'no url'},
        {'title': 'empty', 'url': ''},
        {'title': 'kept', 'url': 'https://example.test/d/ok'},
      ],
    });

    expect(parsed, hasLength(1));
    expect(parsed.single.url, 'https://example.test/d/ok');
  });

  test('survives junk responses', () {
    expect(One11477Scraper.parseStreams(null), isEmpty);
    expect(One11477Scraper.parseStreams('nope'), isEmpty);
    expect(One11477Scraper.parseStreams({'streams': 'nope'}), isEmpty);
    expect(One11477Scraper.parseStreams({'streams': [1, 2, 3]}), isEmpty);
  });
}
