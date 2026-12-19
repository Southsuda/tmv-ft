import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/features/livetv/live_player_screen.dart';

void main() {
  group('LivePlayerScreen.candidatesFor', () {
    test('tries the catalogue extension first, then hls, then raw ts', () {
      final c = LivePlayerScreen.candidatesFor(
        'http://panel.tv/live/u/p/1234.ts',
      );
      expect(c.first, 'http://panel.tv/live/u/p/1234.ts');
      expect(c, contains('http://panel.tv/live/u/p/1234.m3u8'));
      expect(c, contains('http://panel.tv/live/u/p/1234.mp4'));
      expect(c.toSet().length, c.length, reason: 'no duplicates');
    });

    test('a .m3u8 url keeps ts as a fallback', () {
      final c = LivePlayerScreen.candidatesFor(
        'http://panel.tv/live/u/p/9.m3u8',
      );
      expect(c.first, 'http://panel.tv/live/u/p/9.m3u8');
      expect(c, contains('http://panel.tv/live/u/p/9.ts'));
    });

    test('preserves a query string across variants', () {
      final c = LivePlayerScreen.candidatesFor('http://h/a.1.ts?token=x');
      expect(c, contains('http://h/a.1.m3u8?token=x'));
    });

    test('a url with no extension is left alone', () {
      expect(LivePlayerScreen.candidatesFor('http://h/live/u/p/7'),
          ['http://h/live/u/p/7']);
    });

    test('an .mpg url keeps mpg first and still offers hls', () {
      final c = LivePlayerScreen.candidatesFor(
        'http://panel.tv/live/u/p/42.mpg',
      );
      expect(c.first, 'http://panel.tv/live/u/p/42.mpg');
      expect(c, contains('http://panel.tv/live/u/p/42.m3u8'));
      expect(c, contains('http://panel.tv/live/u/p/42.mpeg'));
    });
  });
}
