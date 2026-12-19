import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/media/player_surface.dart';

void main() {
  group('isNonFatalMpvError', () {
    test('subtitle failures never count as a dead stream', () {
      expect(
        PlayerSurface.isNonFatalMpvError(
            'sub-add: could not open file: https://x/en.srt'),
        isTrue,
      );
      expect(PlayerSurface.isNonFatalMpvError('Failed to load subtitle: en.vtt'), isTrue);
      expect(PlayerSurface.isNonFatalMpvError('libass: fontselect failed'), isTrue);
      expect(PlayerSurface.isNonFatalMpvError('fontconfig: cannot find font'), isTrue);
      expect(PlayerSurface.isNonFatalMpvError('Could not open/read external file'), isTrue);
      expect(PlayerSurface.isNonFatalMpvError('ao/audiotrack: device lost'), isTrue);
    });

    test('genuine stream failures still count', () {
      expect(PlayerSurface.isNonFatalMpvError('Failed to open https://cdn/x/master.m3u8'),
          isFalse);
      expect(PlayerSurface.isNonFatalMpvError('HTTP error 403'), isFalse);
      expect(PlayerSurface.isNonFatalMpvError('Failed to recognize file format.'), isFalse);
      expect(PlayerSurface.isNonFatalMpvError('EOF reached before headers'), isFalse);
    });
  });
}
