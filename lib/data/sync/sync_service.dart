/// Cloud sync — port of `data/repository/SyncRepository.kt`.
///
/// Trees (shared with the shipping Android and web apps):
/// ```
/// profiles/{uid}/{profileId}            { name, color, createdAt }
/// watchlists/{uid}/{profileId}/{tmdbId} { type, title, posterPath, voteAverage, releaseYear, addedAt }
/// continue_watching/{uid}/{profileId}/{tmdbId}
///                                       { type, title, posterPath, timestamp, progress, duration, season?, episode?, episodeTitle? }
/// ```
/// `progress`/`duration` are seconds on the wire (the web app reads them that
/// way); [cloudProgressToMs] normalises the mixed units found in the wild.
library;

import 'package:drift/drift.dart' show Value;
import 'package:firebase_database/firebase_database.dart';

import '../../core/settings_service.dart';
import '../../services/episode_progress_service.dart';
import '../../shared/logger.dart';
import '../db/app_db.dart';
import '../models/tmdb_models.dart';
import '../tmdb_api.dart';
import 'sync_payloads.dart';

abstract class SyncService {
  bool get enabled;

  /// Pull profiles + watchlist + progress for [uid] (Kotlin `syncAllFromCloud`).
  Future<void> syncAllFromCloud(String uid);

  Future<void> uploadProfile(Profile profile);
  Future<void> deleteProfile(String uid, String profileId);
  Future<void> uploadWatchlist(WatchlistItem item);
  Future<void> removeWatchlist(String tmdbId, String profileId, String uid);
  Future<void> uploadProgress(ContinueWatchingData item);
  Future<void> removeProgress(String tmdbId, String profileId, String uid);
}

/// Used when Firebase is unavailable, or when the session must not sync
/// (anonymous / signed out). Every call is a logged no-op.
class NoopSyncService implements SyncService {
  @override
  bool get enabled => false;

  @override
  Future<void> syncAllFromCloud(String uid) async =>
      log('sync skipped (local-only session)');

  @override
  Future<void> uploadProfile(Profile profile) async {}
  @override
  Future<void> deleteProfile(String uid, String profileId) async {}
  @override
  Future<void> uploadWatchlist(WatchlistItem item) async {}
  @override
  Future<void> removeWatchlist(String tmdbId, String profileId, String uid) async {}
  @override
  Future<void> uploadProgress(ContinueWatchingData item) async {}
  @override
  Future<void> removeProgress(String tmdbId, String profileId, String uid) async {}
}

class FirebaseSyncService implements SyncService {
  FirebaseSyncService({
    required AppDb db,
    required TmdbApi api,
    required SettingsService settings,
    FirebaseDatabase? database,
    EpisodeProgressService? episodeProgressService,
  })  : _db = db,
        _api = api,
        _settings = settings,
        _episodeProgressService = episodeProgressService,
        _dbRef = (database ?? FirebaseDatabase.instance).ref();

  final AppDb _db;
  final TmdbApi _api;
  final SettingsService _settings;
  final EpisodeProgressService? _episodeProgressService;
  final DatabaseReference _dbRef;

  @override
  bool get enabled => true;

  /// `MovieRepository.getDetails` equivalent, straight off the TMDB client.
  Future<MovieDetailResponse> _details(int id, String type) =>
      type == 'movie' ? _api.getMovieDetails(id) : _api.getTvDetails(id);

  // ── pull ──────────────────────────────────────────────────────────────────
  @override
  Future<void> syncAllFromCloud(String uid) async {
    log('sync: pulling cloud state for $uid');
    try {
      final profilesSnap = await _dbRef.child('profiles').child(uid).get();

      // Kotlin clears only once the replacement is in hand.
      // Snapshot local progress BEFORE the owner-level clear so the
      // per-profile pull can restore rows that are newer than the cloud.
      final localProgressSnapshot = await _db.continueWatchingForOwner(uid);
      await _db.clearWatchlistByOwner(uid);
      await _db.clearContinueWatchingByOwner(uid);

      String? firstProfileId;
      final profileIds = <String>[];

      if (profilesSnap.exists && profilesSnap.value is Map) {
        final data = profilesSnap.value as Map;
        final companions = <ProfilesCompanion>[];

        for (final entry in data.entries) {
          final profile =
              parseCloudProfile('${entry.key}', entry.value, ownerId: uid);
          if (profile == null) continue;
          firstProfileId ??= profile.id;
          profileIds.add(profile.id);
          companions.add(ProfilesCompanion.insert(
            id: profile.id,
            ownerId: Value(uid),
            name: profile.name,
            avatarColor: profile.avatarColor,
          ));
        }

        // Atomic swap in a single database transaction so profilesStream never
        // emits 1, 2, 3... partial profile updates to UI.
        await _db.replaceProfiles(uid, companions);
        log('sync: pulled ${companions.length} profile(s) for $uid (atomic)');

        for (final pid in profileIds) {
          await _pullWatchlist(uid, pid);
          await _pullProgress(
            uid,
            pid,
            localSnapshot: localProgressSnapshot
                .where((r) => r.profileId == pid)
                .toList(),
          );
        }
      } else {
        // Cloud empty -> create the same default profile the Android app does.
        final defaultId = DateTime.now().microsecondsSinceEpoch.toString();
        final profile = Profile(
          id: defaultId,
          ownerId: uid,
          name: 'Main',
          avatarColor: webColorToAndroid('color-1'),
        );
        await _db.insertProfile(ProfilesCompanion.insert(
          id: defaultId,
          ownerId: Value(uid),
          name: 'Main',
          avatarColor: webColorToAndroid('color-1'),
        ));
        await uploadProfile(profile);
        firstProfileId = defaultId;
        log('sync: cloud was empty, created default profile "Main"');
      }

      final current = _settings.currentProfileId;
      final currentStillExists = current != null &&
          (profileIds.contains(current) || firstProfileId == current);

      if (!currentStillExists && firstProfileId != null) {
        await _settings.setCurrentProfileId(firstProfileId);
        log('sync: current profile missing/unset, fell back to $firstProfileId');
      } else {
        log('sync: preserving active profile ${_settings.currentProfileId}');
      }
    } catch (e) {
      log('sync: pull failed: $e');
    }
  }

  Future<void> _pullWatchlist(String uid, String profileId) async {
    final snap = await _dbRef
        .child('watchlists')
        .child(uid)
        .child(profileId)
        .get();
    if (!snap.exists || snap.value is! Map) return;
    final data = snap.value as Map;
    await _db.clearWatchlistByOwnerProfile(uid, profileId);
    var n = 0;
    for (final entry in data.entries) {
      final item = parseCloudWatchlistItem('${entry.key}', entry.value);
      if (item == null) continue;
      var title = item.title;
      var posterPath = item.posterPath;
      var voteAverage = item.voteAverage;
      var releaseYear = item.releaseYear;
      if (item.needsHydration) {
        // Kotlin hydrates a blank title from TMDB during the pull.
        try {
          final d = await _details(item.tmdbId, item.mediaType);
          title = d.displayTitle;
          posterPath = d.posterPath;
          voteAverage = d.voteAverage;
          releaseYear = d.displayYear;
        } catch (e) {
          log('sync: hydrate failed for ${item.tmdbId}: $e');
        }
      }
      await _db.addToWatchlist(WatchlistItemsCompanion.insert(
        tmdbId: item.tmdbId,
        profileId: profileId,
        ownerId: Value(uid),
        mediaType: item.mediaType,
        title: title,
        posterPath: Value(posterPath),
        voteAverage: Value(voteAverage),
        releaseYear: Value(releaseYear),
        addedAt: item.addedAt,
      ));
      n++;
    }
    log('sync: watchlist $profileId <- $n item(s)');
  }

  Future<void> _pullProgress(
    String uid,
    String profileId, {
    List<ContinueWatchingData>? localSnapshot,
  }) async {
    final snap = await _dbRef
        .child('continue_watching')
        .child(uid)
        .child(profileId)
        .get();
    if (!snap.exists || snap.value is! Map) return;
    final data = snap.value as Map;
    // Snapshot local rows before the wholesale replace: the pull is
    // newest-wins per row (see [cloudProgressWins]), so a local row that is
    // newer than its cloud counterpart — or missing from the cloud entirely —
    // is restored afterwards instead of being destroyed by a stale snapshot.
    final localRows = localSnapshot ??
        await _db.continueWatchingStream(profileId, uid).first;
    final cloudUpdatedAtById = <int, int>{};
    await _db.clearContinueWatchingByOwnerProfile(uid, profileId);
    var n = 0;
    for (final entry in data.entries) {
      final item = parseCloudProgressItem('${entry.key}', entry.value);
      if (item == null) continue;
      cloudUpdatedAtById[item.tmdbId] = item.updatedAt;
      var title = item.title;
      var posterPath = item.posterPath;
      var episodeTitle = item.episodeTitle;
      if (item.needsHydration) {
        try {
          final d = await _details(item.tmdbId, item.mediaType);
          title = d.displayTitle;
          posterPath = d.posterPath;
        } catch (e) {
          log('sync: hydrate failed for ${item.tmdbId}: $e');
        }
      }
      if (item.needsEpisodeTitle) {
        try {
          final sd = await _api.getSeasonDetails(item.tmdbId, item.season!);
          for (final ep in sd.episodes) {
            if (ep.episodeNumber == item.episode) episodeTitle = ep.name;
          }
        } catch (_) {}
      }
      await _db.upsertContinueWatching(ContinueWatchingCompanion.insert(
        tmdbId: item.tmdbId,
        profileId: profileId,
        ownerId: Value(uid),
        mediaType: item.mediaType,
        title: title,
        posterPath: Value(posterPath),
        season: Value(item.season),
        episode: Value(item.episode),
        episodeTitle: Value(episodeTitle),
        progressMs: Value(item.progressMs),
        durationMs: Value(item.durationMs),
        updatedAt: item.updatedAt,
      ));
      if (_episodeProgressService != null && entry.value is Map) {
        final valMap = entry.value as Map;
        final epMap = valMap['episodes'];
        if (epMap is Map) {
          await _episodeProgressService.importCloudEpisodes(
            profileId: profileId,
            tmdbId: item.tmdbId,
            cloudEpisodes: epMap,
          );
        }
      }
      n++;
    }

    // Restore local rows the cloud snapshot lost to: newer local progress,
    // or rows the cloud does not have at all. The restored row is also
    // re-uploaded so the cloud copy heals instead of clobbering again on the
    // next pull.
    var restored = 0;
    for (final local in localRows) {
      if (cloudProgressWins(
        cloudUpdatedAt: cloudUpdatedAtById[local.tmdbId] ?? 0,
        localUpdatedAt: local.updatedAt,
      )) {
        continue;
      }
      await _db.upsertContinueWatching(ContinueWatchingCompanion.insert(
        tmdbId: local.tmdbId,
        profileId: profileId,
        ownerId: Value(uid),
        mediaType: local.mediaType,
        title: local.title,
        posterPath: Value(local.posterPath),
        season: Value(local.season),
        episode: Value(local.episode),
        episodeTitle: Value(local.episodeTitle),
        progressMs: Value(local.progressMs),
        durationMs: Value(local.durationMs),
        updatedAt: local.updatedAt,
      ));
      try {
        await uploadProgress(local);
      } catch (e) {
        log('sync: re-upload of restored ${local.tmdbId} failed: $e');
      }
      restored++;
    }
    if (restored > 0) {
      log('sync: restored $restored newer local progress row(s) for $profileId');
    }

    if (_episodeProgressService != null) {
      try {
        final epSnap = await _dbRef
            .child('episode_progress')
            .child(uid)
            .child(profileId)
            .get();
        if (epSnap.exists && epSnap.value is Map) {
          final epData = epSnap.value as Map;
          for (final showEntry in epData.entries) {
            final tmdbId = int.tryParse('${showEntry.key}');
            if (tmdbId != null && showEntry.value is Map) {
              await _episodeProgressService.importCloudEpisodes(
                profileId: profileId,
                tmdbId: tmdbId,
                cloudEpisodes: showEntry.value as Map,
              );
            }
          }
        }
      } catch (e) {
        log('sync: pull episode_progress failed: $e');
      }
    }
    log('sync: continue_watching $profileId <- $n item(s)');
  }

  // ── push ──────────────────────────────────────────────────────────────────
  @override
  Future<void> uploadProfile(Profile profile) async {
    final uid = profile.ownerId == 'guest' ? null : profile.ownerId;
    if (uid == null) return;
    await _dbRef.child('profiles').child(uid).child(profile.id).set(
          profilePayload(
            name: profile.name,
            avatarColor: profile.avatarColor,
            createdAt: DateTime.now().millisecondsSinceEpoch,
          ),
        );
    log('sync: profile uploaded ($uid/${profile.id})');
  }

  @override
  Future<void> deleteProfile(String uid, String profileId) async {
    await _dbRef.child('profiles').child(uid).child(profileId).remove();
    await _dbRef.child('watchlists').child(uid).child(profileId).remove();
    await _dbRef.child('continue_watching').child(uid).child(profileId).remove();
    log('sync: profile deleted ($uid/$profileId)');
  }

  @override
  Future<void> uploadWatchlist(WatchlistItem item) async {
    final uid = item.ownerId == 'guest' ? null : item.ownerId;
    if (uid == null) return;
    await _dbRef
        .child('watchlists')
        .child(uid)
        .child(item.profileId)
        .child('${item.tmdbId}')
        .set(watchlistPayload(
          mediaType: item.mediaType,
          title: item.title,
          posterPath: item.posterPath,
          voteAverage: item.voteAverage,
          releaseYear: item.releaseYear,
          addedAt: item.addedAt,
        ));
    log('sync: watchlist pushed ${item.tmdbId} ($uid/${item.profileId})');
  }

  @override
  Future<void> removeWatchlist(String tmdbId, String profileId, String uid) async {
    await _dbRef
        .child('watchlists')
        .child(uid)
        .child(profileId)
        .child(tmdbId)
        .remove();
    log('sync: watchlist removed $tmdbId ($uid/$profileId)');
  }

  @override
  Future<void> uploadProgress(ContinueWatchingData item) async {
    final uid = item.ownerId == 'guest' ? null : item.ownerId;
    if (uid == null) return;
    await _dbRef
        .child('continue_watching')
        .child(uid)
        .child(item.profileId)
        .child('${item.tmdbId}')
        .update(progressPayload(
          mediaType: item.mediaType,
          title: item.title,
          posterPath: item.posterPath,
          updatedAt: item.updatedAt,
          progressMs: item.progressMs,
          durationMs: item.durationMs,
          season: item.season,
          episode: item.episode,
          episodeTitle: item.episodeTitle,
        ));

    // For TV shows: log this specific episode's timestamp & progress
    if (item.mediaType == 'tv' && item.season != null && item.episode != null) {
      final epPayload = <String, Object?>{
        'season': item.season,
        'episode': item.episode,
        'episodeTitle': item.episodeTitle,
        'progressMs': item.progressMs,
        'durationMs': item.durationMs,
        'progress': item.progressMs ~/ 1000,
        'duration': item.durationMs ~/ 1000,
        'timestamp': item.updatedAt,
      };

      try {
        await _dbRef
            .child('continue_watching')
            .child(uid)
            .child(item.profileId)
            .child('${item.tmdbId}')
            .child('episodes')
            .child('${item.season}_${item.episode}')
            .set(epPayload);

        await _dbRef
            .child('episode_progress')
            .child(uid)
            .child(item.profileId)
            .child('${item.tmdbId}')
            .child('${item.season}_${item.episode}')
            .set(epPayload);

        log('sync: logged episode progress for ${item.tmdbId} S${item.season}E${item.episode} (${item.progressMs}ms)');
      } catch (e) {
        log('sync: episode progress logging failed: $e');
      }
    }

    log('sync: progress pushed ${item.tmdbId} '
        '${item.progressMs ~/ 1000}s/${item.durationMs ~/ 1000}s '
        '($uid/${item.profileId})');
  }

  @override
  Future<void> removeProgress(String tmdbId, String profileId, String uid) async {
    await _dbRef
        .child('continue_watching')
        .child(uid)
        .child(profileId)
        .child(tmdbId)
        .remove();
    log('sync: progress removed $tmdbId ($uid/$profileId)');
  }
}
