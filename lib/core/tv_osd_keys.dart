/// The TV player's key table: what each remote key does while a title is
/// playing, and whether the OSD is open changes the answer.
///
/// Pure so the whole matrix is unit tested (`test/tv_osd_test.dart`) — the one
/// part of a player that is genuinely hard to check by watching a television.
///
/// Design rules, from §5.3 of the plan ("what must stop being a gesture"):
///
/// * LEFT/RIGHT **seek** — they replace drag-to-seek and double-tap-to-seek.
/// * OK toggles playback when the OSD is open, and only *reveals* the OSD when
///   it is closed, so a stray OK never pauses a film the user was watching.
/// * UP opens the episode strip (the phone's "episodes" sheet).
/// * BACK is deliberately absent: the screen owns the ladder (OSD → details),
///   and the shell's `resolveTvBack` decides.
library;

import 'package:flutter/services.dart';

import 'tv_keys.dart';

enum TvOsdCommand {
  /// OK while the OSD is open.
  togglePlayPause,

  /// OK (or any D-pad key) while the OSD is closed: show it, change nothing.
  showOsd,

  /// OK while the OSD is closed and a skip segment banner is active.
  skipSegment,

  seekBackward,
  seekForward,

  /// UP: the episode strip / next-episode affordance.
  openEpisodes,

  /// Playback keys (85/126/127/89/90) — always act, OSD or not, because a
  /// remote with transport buttons should not need the OSD.
  mediaPlay,
  mediaPause,
  nothing,
}

TvOsdCommand resolveOsdKey(
  LogicalKeyboardKey key, {
  required bool osdVisible,
  bool skipActive = false,
}) {
  // Media keys work regardless of the OSD.
  final media = mediaActionForKey(key);
  if (media != null) {
    return switch (media) {
      TvMediaAction.playPause => TvOsdCommand.togglePlayPause,
      TvMediaAction.play => TvOsdCommand.mediaPlay,
      TvMediaAction.pause => TvOsdCommand.mediaPause,
      TvMediaAction.rewind => TvOsdCommand.seekBackward,
      TvMediaAction.fastForward => TvOsdCommand.seekForward,
    };
  }

  if (key == LogicalKeyboardKey.select ||
      key == LogicalKeyboardKey.enter ||
      key == LogicalKeyboardKey.numpadEnter ||
      key == LogicalKeyboardKey.gameButtonA) {
    if (!osdVisible && skipActive) return TvOsdCommand.skipSegment;
    return osdVisible ? TvOsdCommand.togglePlayPause : TvOsdCommand.showOsd;
  }
  if (key == LogicalKeyboardKey.arrowLeft) return TvOsdCommand.seekBackward;
  if (key == LogicalKeyboardKey.arrowRight) return TvOsdCommand.seekForward;
  if (key == LogicalKeyboardKey.arrowUp) return TvOsdCommand.openEpisodes;
  if (key == LogicalKeyboardKey.arrowDown) return TvOsdCommand.showOsd;
  return TvOsdCommand.nothing;
}

extension TvOsdCommandX on TvOsdCommand {
  /// Greppable name: `tv osd: seek-forward`.
  String get wire => switch (this) {
        TvOsdCommand.togglePlayPause => 'toggle-play-pause',
        TvOsdCommand.showOsd => 'show-osd',
        TvOsdCommand.skipSegment => 'skip-segment',
        TvOsdCommand.seekBackward => 'seek-backward',
        TvOsdCommand.seekForward => 'seek-forward',
        TvOsdCommand.openEpisodes => 'open-episodes',
        TvOsdCommand.mediaPlay => 'media-play',
        TvOsdCommand.mediaPause => 'media-pause',
        TvOsdCommand.nothing => 'nothing',
      };
}
