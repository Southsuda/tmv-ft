import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/data/scrapers/vidbolt_scraper.dart';

void main() {
  group('parseVidboltAnswer', () {
    test('sources list becomes one row each, qualities normalised', () {
      final found = parseVidboltAnswer(
        '{"stream":{"server":"direct","sources":['
        '{"url":"https://cdn/x/a.m3u8","quality":"1080","kind":"hls","language":"English"},'
        '{"url":"https://cdn/x/b.mp4","quality":"720p","kind":"mp4","language":"auto"}'
        ']}}',
      );
      expect(found, hasLength(2));
      expect(found[0].provider, 'VidBolt · Direct');
      expect(found[0].title, '1080p · English');
      expect(found[1].title, '720p');
    });

    test('bare stream url becomes the row when sources are absent', () {
      final found = parseVidboltAnswer(
        '{"stream":{"server":"flare","url":"https://cdn/x/v.mp4",'
        '"quality":"HD","language":"Hindi"}}',
      );
      expect(found.single.provider, 'VidBolt · Flare');
      expect(found.single.title, 'HD · Hindi');
    });

    test('missing server names the Direct fallback', () {
      final found = parseVidboltAnswer(
        '{"stream":{"url":"https://cdn/x/v.mp4"}}',
      );
      expect(found.single.provider, 'VidBolt · Direct');
      expect(found.single.title, 'Auto');
    });

    test('junk degrades to empty', () {
      expect(parseVidboltAnswer('{}'), isEmpty);
      expect(parseVidboltAnswer('{"stream":null}'), isEmpty);
      expect(parseVidboltAnswer('not json'), isEmpty);
      expect(
        parseVidboltAnswer('{"stream":{"sources":[{"url":""}}}}'),
        isEmpty,
      );
    });
  });
}
