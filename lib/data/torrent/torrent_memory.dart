/// Remembers which torrent a title was last played from.
///
/// Why: the user asked that "continuing/resuming a torrented content" skip the
/// picker. Pressing Play on something you were already watching from a torrent
/// should go straight back into that swarm at your saved position — picking a
/// different release mid-series is a deliberate act, not a default.
///
/// Keyed per episode for TV: a season pack is one torrent but each episode is a
/// different choice, and S01E02 has no business inheriting S01E01's row.
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'torrent_release.dart';

const String _prefix = 'torrent.last.';

/// Stable key for a title/episode. Exposed so the picker and the player agree
/// on what "the same thing" means.
String torrentMemoryKey({
  required String itemType,
  required int itemId,
  int season = 1,
  int episode = 1,
}) =>
    itemType == 'tv'
        ? '$_prefix$itemType:$itemId:$season:$episode'
        : '$_prefix$itemType:$itemId';

class TorrentMemory {
  TorrentMemory(this._prefs);

  final SharedPreferences _prefs;

  static Future<TorrentMemory> create() async =>
      TorrentMemory(await SharedPreferences.getInstance());

  TorrentRelease? lastFor({
    required String itemType,
    required int itemId,
    int season = 1,
    int episode = 1,
  }) {
    final raw = _prefs.getString(torrentMemoryKey(
        itemType: itemType, itemId: itemId, season: season, episode: episode));
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map<String, dynamic>;
      final release = TorrentRelease.fromJson(map);
      if (release.infoHash.isEmpty) return null;
      return release;
    } catch (_) {
      return null;
    }
  }

  Future<void> remember(
    TorrentRelease release, {
    required String itemType,
    required int itemId,
    int season = 1,
    int episode = 1,
  }) =>
      _prefs.setString(
        torrentMemoryKey(
            itemType: itemType, itemId: itemId, season: season, episode: episode),
        jsonEncode(release.toJson()),
      );

  Future<void> forget({
    required String itemType,
    required int itemId,
    int season = 1,
    int episode = 1,
  }) =>
      _prefs.remove(torrentMemoryKey(
          itemType: itemType, itemId: itemId, season: season, episode: episode));
}
