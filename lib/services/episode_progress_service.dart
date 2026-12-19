import 'dart:async';
import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

class EpisodeProgressEntry {
  final int season;
  final int episode;
  final int progressMs;
  final int durationMs;
  final int updatedAt;

  const EpisodeProgressEntry({
    required this.season,
    required this.episode,
    required this.progressMs,
    required this.durationMs,
    required this.updatedAt,
  });

  double get fraction =>
      durationMs > 0 ? (progressMs / durationMs).clamp(0.0, 1.0) : 0.0;

  Map<String, dynamic> toJson() => {
        'season': season,
        'episode': episode,
        'progressMs': progressMs,
        'durationMs': durationMs,
        'updatedAt': updatedAt,
      };

  factory EpisodeProgressEntry.fromJson(Map<String, dynamic> json) =>
      EpisodeProgressEntry(
        season: (json['season'] as num?)?.toInt() ?? 1,
        episode: (json['episode'] as num?)?.toInt() ?? 1,
        progressMs: (json['progressMs'] as num?)?.toInt() ?? 0,
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      );
}

class EpisodeProgressService {
  EpisodeProgressService(this._prefs);
  final SharedPreferences _prefs;

  static const String _prefix = 'ep_progress_';

  // In-memory cache for ultra-fast sync lookups: key is "$profileId:$tmdbId:$season:$episode"
  final Map<String, EpisodeProgressEntry> _memory = {};
  final _updateStreamController =
      StreamController<({int tmdbId, int season, int episode})>.broadcast();

  Stream<({int tmdbId, int season, int episode})> get updates =>
      _updateStreamController.stream;

  String _key(String profileId, int tmdbId, int season, int episode) =>
      '$profileId:$tmdbId:$season:$episode';

  String _storageKey(String profileId, int tmdbId) =>
      '$_prefix${profileId}_$tmdbId';

  Future<void> saveProgress({
    required String profileId,
    required int tmdbId,
    required int season,
    required int episode,
    required int progressMs,
    required int durationMs,
    int? updatedAt,
  }) async {
    final entry = EpisodeProgressEntry(
      season: season,
      episode: episode,
      progressMs: progressMs,
      durationMs: durationMs,
      updatedAt: updatedAt ?? DateTime.now().millisecondsSinceEpoch,
    );
    _memory[_key(profileId, tmdbId, season, episode)] = entry;

    final sKey = _storageKey(profileId, tmdbId);
    Map<String, dynamic> map = {};
    final existing = _prefs.getString(sKey);
    if (existing != null && existing.isNotEmpty) {
      try {
        map = Map<String, dynamic>.from(jsonDecode(existing) as Map);
      } catch (_) {}
    }
    map['${season}_$episode'] = entry.toJson();
    await _prefs.setString(sKey, jsonEncode(map));
    _updateStreamController
        .add((tmdbId: tmdbId, season: season, episode: episode));
  }

  EpisodeProgressEntry? getProgress({
    required String profileId,
    required int tmdbId,
    required int season,
    required int episode,
  }) {
    final mem = _memory[_key(profileId, tmdbId, season, episode)];
    if (mem != null) return mem;

    final sKey = _storageKey(profileId, tmdbId);
    final raw = _prefs.getString(sKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final map = jsonDecode(raw) as Map;
      final epRaw = map['${season}_$episode'];
      if (epRaw is Map) {
        final entry = EpisodeProgressEntry.fromJson(
            Map<String, dynamic>.from(epRaw));
        _memory[_key(profileId, tmdbId, season, episode)] = entry;
        return entry;
      }
    } catch (_) {}
    return null;
  }

  Map<int, double> getSeasonFractions({
    required String profileId,
    required int tmdbId,
    required int season,
  }) {
    final result = <int, double>{};
    final sKey = _storageKey(profileId, tmdbId);
    final raw = _prefs.getString(sKey);
    if (raw != null && raw.isNotEmpty) {
      try {
        final map = jsonDecode(raw) as Map;
        for (final entry in map.entries) {
          final parts = entry.key.toString().split('_');
          if (parts.length == 2 && int.tryParse(parts[0]) == season) {
            final epNum = int.tryParse(parts[1]);
            if (epNum != null && entry.value is Map) {
              final epEntry = EpisodeProgressEntry.fromJson(
                  Map<String, dynamic>.from(entry.value as Map));
              _memory[_key(profileId, tmdbId, season, epNum)] = epEntry;
              if (epEntry.durationMs > 0) {
                result[epNum] = epEntry.fraction;
              }
            }
          }
        }
      } catch (_) {}
    }
    return result;
  }

  Future<void> importCloudEpisodes({
    required String profileId,
    required int tmdbId,
    required Map<dynamic, dynamic> cloudEpisodes,
  }) async {
    final sKey = _storageKey(profileId, tmdbId);
    Map<String, dynamic> map = {};
    final existing = _prefs.getString(sKey);
    if (existing != null && existing.isNotEmpty) {
      try {
        map = Map<String, dynamic>.from(jsonDecode(existing) as Map);
      } catch (_) {}
    }

    bool changed = false;
    for (final entry in cloudEpisodes.entries) {
      if (entry.value is Map) {
        final epData = entry.value as Map;
        final s = (epData['season'] as num?)?.toInt();
        final e = (epData['episode'] as num?)?.toInt();
        final p = (epData['progressMs'] as num?)?.toInt() ??
            (((epData['progress'] as num?)?.toInt() ?? 0) * 1000);
        final d = (epData['durationMs'] as num?)?.toInt() ??
            (((epData['duration'] as num?)?.toInt() ?? 0) * 1000);
        final t = (epData['timestamp'] as num?)?.toInt() ?? 0;
        if (s != null && e != null && d > 0) {
          // Newest-wins, same rule as the Continue Watching pull: a stale
          // cloud episode entry must not overwrite newer local progress.
          final existing = getProgress(
            profileId: profileId,
            tmdbId: tmdbId,
            season: s,
            episode: e,
          );
          if (existing != null && existing.updatedAt > t) continue;
          final epEntry = EpisodeProgressEntry(
            season: s,
            episode: e,
            progressMs: p,
            durationMs: d,
            updatedAt: t,
          );
          _memory[_key(profileId, tmdbId, s, e)] = epEntry;
          map['${s}_$e'] = epEntry.toJson();
          changed = true;
          _updateStreamController.add((tmdbId: tmdbId, season: s, episode: e));
        }
      }
    }
    if (changed) {
      await _prefs.setString(sKey, jsonEncode(map));
    }
  }

  void dispose() {
    _updateStreamController.close();
  }
}
