import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tmovies_flutter/core/tv_keys.dart';

/// Remote-key table. Android sends 85/126/127/89/90 for the transport keys and
/// Flutter surfaces them as `LogicalKeyboardKey.media*`; the player maps those
/// to actions and everything else falls through to normal focus handling.
void main() {
  group('mediaActionForKey', () {
    test('play/pause (85) toggles', () {
      expect(mediaActionForKey(LogicalKeyboardKey.mediaPlayPause),
          TvMediaAction.playPause);
    });

    test('play (126) and pause (127) are distinct', () {
      expect(mediaActionForKey(LogicalKeyboardKey.mediaPlay), TvMediaAction.play);
      expect(mediaActionForKey(LogicalKeyboardKey.mediaPause), TvMediaAction.pause);
    });

    test('rewind (89) and fast-forward (90) map to seeks', () {
      expect(mediaActionForKey(LogicalKeyboardKey.mediaRewind),
          TvMediaAction.rewind);
      expect(mediaActionForKey(LogicalKeyboardKey.mediaFastForward),
          TvMediaAction.fastForward);
    });

    test('D-pad and ordinary keys are not media keys', () {
      for (final key in [
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
        LogicalKeyboardKey.arrowLeft,
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.select,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.escape,
        LogicalKeyboardKey.space,
        LogicalKeyboardKey.mediaStop,
      ]) {
        expect(mediaActionForKey(key), isNull, reason: '$key must fall through');
      }
    });

    test('wire names are greppable', () {
      expect(TvMediaAction.playPause.wire, 'play-pause');
      expect(TvMediaAction.fastForward.wire, 'fast-forward');
      expect(kTvSeekStepSeconds, 10);
    });
  });
}
