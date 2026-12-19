/// Next-episode rules for the player (plan P2).
///
/// Pure on purpose: "an episode ending advances to the next with the correct
/// URL" is acceptance criteria, so the decision of *which* episode comes next is
/// unit-tested rather than buried in the widget.
library;

import '../../data/models/tmdb_models.dart';

/// A season/episode pair.
class EpisodeRef {
  const EpisodeRef(this.season, this.episode);
  final int season;
  final int episode;

  @override
  String toString() => 'S$season:E$episode';

  @override
  bool operator ==(Object other) =>
      other is EpisodeRef && other.season == season && other.episode == episode;

  @override
  int get hashCode => Object.hash(season, episode);
}

/// The episode after [current], or null at the end of the series.
///
/// Walks `seasons` (TMDB `tv/{id}` seasons, each carrying `episode_count`):
/// ever upward within the season, otherwise the first episode of the next
/// numbered season. Season 0 (specials) is skipped, matching the season dropdown
/// in the Android details screen. A season with an unknown episode count cannot
/// be walked into, but a *later* season still can.
EpisodeRef? nextEpisode({
  required int season,
  required int episode,
  required List<Season> seasons,
}) {
  final walkable = seasons.where((s) => s.seasonNumber > 0).toList()
    ..sort((a, b) => a.seasonNumber.compareTo(b.seasonNumber));

  for (final s in walkable) {
    if (s.seasonNumber == season) {
      if (s.episodeCount > 0 && episode < s.episodeCount) {
        return EpisodeRef(season, episode + 1);
      }
      break; // last episode of this season (or unknown count) — fall through
    }
  }

  for (final s in walkable) {
    if (s.seasonNumber > season && s.episodeCount > 0) {
      return EpisodeRef(s.seasonNumber, 1);
    }
  }
  return null;
}

/// Whether a progress report means "this episode is finished".
///
/// The embed reports every 10 s, so completion has to be recognised from the
/// numbers: at least [threshold] of the duration, with a real duration known.
/// Android's continue-watching row stops showing a *movie* past 95 %; for the
/// advance we use 98 % so a report a few seconds early does not skip an ending.
bool episodeFinished(
  int progressMs,
  int durationMs, {
  double threshold = 0.98,
}) =>
    durationMs > 0 && progressMs > 0 && progressMs >= durationMs * threshold;
