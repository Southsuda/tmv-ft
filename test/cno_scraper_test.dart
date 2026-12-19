import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/cno_scraper.dart';

void main() {
  group('parseCnoResponse', () {
    test('HLS master yields the first variant with its resolution', () {
      final s = parseCnoResponse(
        3,
        '#EXTM3U\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=8000000,RESOLUTION=1920x1080\n'
        'https://cdn/x/1080.m3u8\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=4000000,RESOLUTION=1280x720\n'
        'https://cdn/x/720.m3u8\n',
      );
      expect(s, isNotNull);
      expect(s!.url, 'https://cdn/x/1080.m3u8');
      expect(s.title, '1920x1080');
      expect(s.provider, 'CNO · Server 3');
      expect(s.headers?['Referer'], 'https://cno.to/');
    });

    test('bare media playlist yields its first line', () {
      final s = parseCnoResponse(
        1,
        '#EXTM3U\n#EXT-X-VERSION:3\nhttps://cdn/x/index.m3u8\n',
      );
      expect(s, isNotNull);
      expect(s!.url, 'https://cdn/x/index.m3u8');
      expect(s.title, 'Auto');
    });

    test('relative variant URLs resolve against cno.to', () {
      final s = parseCnoResponse(
        7,
        '#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1000\n/play/abc.m3u8\n',
      );
      expect(s!.url, 'https://cno.to/play/abc.m3u8');
    });

    test('JSON url/file/stream answers become rows', () {
      for (final body in [
        '{"url":"https://cdn/x/a.mp4","quality":"720p"}',
        '{"file":"https://cdn/x/b.mp4"}',
        '{"stream":"https://cdn/x/c.m3u8","quality":"1080"}',
      ]) {
        final s = parseCnoResponse(2, body);
        expect(s, isNotNull, reason: body);
        expect(s!.url, startsWith('https://cdn/x/'));
      }
    });

    test('errors and junk degrade to null', () {
      expect(parseCnoResponse(1, '{"error":"Not found"}'), isNull);
      expect(parseCnoResponse(1, ''), isNull);
      expect(parseCnoResponse(1, '<html>nope</html>'), isNull);
      expect(parseCnoResponse(1, '#EXTM3U\n#COMMENT only\n'), isNull);
      expect(parseCnoResponse(1, '{"url":"/relative/x.mp4"}'), isNull);
    });
  });
}
