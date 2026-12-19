/// Remote-control key mapping, kept out of the widgets so it can be tested as a
/// table.
///
/// Android TV remotes send two kinds of key:
///
/// * **D-pad** (19/20/21/22/23) — Flutter turns those into
///   `LogicalKeyboardKey.arrow{Up,Down,Left,Right}` and `select`, which the
///   framework's default shortcuts already route into focus traversal and
///   `ActivateIntent`. Nothing to map here.
/// * **Media keys** (85 play/pause, 126 play, 127 pause, 89 rewind, 90
///   fast-forward) — these have no default behaviour, so the player maps them
///   itself. That is what this file decides.
library;

import 'package:flutter/services.dart';

enum TvMediaAction {
  playPause,
  play,
  pause,
  rewind,
  fastForward,
}

/// `null` when the key is not a media key (the caller should let it through).
TvMediaAction? mediaActionForKey(LogicalKeyboardKey key) {
  if (key == LogicalKeyboardKey.mediaPlayPause) return TvMediaAction.playPause;
  if (key == LogicalKeyboardKey.mediaPlay) return TvMediaAction.play;
  if (key == LogicalKeyboardKey.mediaPause) return TvMediaAction.pause;
  if (key == LogicalKeyboardKey.mediaRewind) return TvMediaAction.rewind;
  if (key == LogicalKeyboardKey.mediaFastForward) {
    return TvMediaAction.fastForward;
  }
  return null;
}

extension TvMediaActionX on TvMediaAction {
  String get wire => switch (this) {
        TvMediaAction.playPause => 'play-pause',
        TvMediaAction.play => 'play',
        TvMediaAction.pause => 'pause',
        TvMediaAction.rewind => 'rewind',
        TvMediaAction.fastForward => 'fast-forward',
      };
}

/// Seconds jumped by LEFT/RIGHT and by the rewind/fast-forward keys. Chosen to
/// match the touch path's double-tap seek so both behave the same.
const int kTvSeekStepSeconds = 10;
