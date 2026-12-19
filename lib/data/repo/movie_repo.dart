/// Repository — port of `data/repository/MovieRepository.kt`.
///
/// Local writes remain the source of truth; when a [SyncService] is supplied
/// (signed-in, non-anonymous session) each write is mirrored to the shared
/// Realtime Database where the Android and web apps expect it. This is the same
/// funnel the Kotlin repository uses, so a new write path only has to call sync
/// from here.
library;

import 'package:drift/drift.dart';

import '../db/app_db.dart';
import '../models/tmdb_models.dart';
import '../sync/sync_service.dart';
import '../tmdb_api.dart';
import '../../services/episode_progress_service.dart';
import 'catalog_source.dart';
import 'continue_watching_rules.dart';

class MovieRepository implements CatalogSource {
  MovieRepository(this._api, this._db, [this._sync, this._episodeProgressService]);

  final TmdbApi _api;
  final AppDb _db;
  final SyncService? _sync;
  final EpisodeProgressService? _episodeProgressService;

  /// True when this instance mirrors writes to the cloud.
  bool get syncEnabled => _sync?.enabled ?? false;

  // ── Remote: TMDB ──────────────────────────────────────────────────────────
  @override
  Future<TmdbListResponse> getTrending() => _api.getTrending();
  Future<TmdbListResponse> getTopRatedMovies() => _api.getTopRatedMovies();
  Future<TmdbListResponse> getPopularTv() => _api.getPopularTv();

  @override
  Future<TmdbListResponse> getDiscoverTv({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  }) =>
      _api.getDiscoverTv(
          genres: genres, sortBy: sortBy, fromYear: fromYear, toYear: toYear, page: page);

  @override
  Future<TmdbListResponse> getDiscoverMovies({
    String? genres,
    String? sortBy,
    String? fromYear,
    String? toYear,
    int page = 1,
  }) =>
      _api.getDiscoverMovies(
          genres: genres, sortBy: sortBy, fromYear: fromYear, toYear: toYear, page: page);

  @override
  Future<List<Genre>> getGenres(String type) => _api.getGenres(type);

  Future<MovieDetailResponse> getDetails(int id, String type) =>
      type == 'movie' ? _api.getMovieDetails(id) : _api.getTvDetails(id);

  Future<CreditsResponse> getCredits(int id, String type) => _api.getCredits(type, id);
  Future<TmdbListResponse> getRecommendations(int id, String type) =>
      _api.getRecommendations(type, id);
  Future<TmdbListResponse> getSimilar(int id, String type) => _api.getSimilar(type, id);
  @override
  Future<TmdbListResponse> searchMulti(String query) => _api.searchMulti(query);
  Future<CollectionResponse> getCollection(int id) => _api.getCollection(id);
  Future<SeasonDetails> getSeasonDetails(int tvId, int season) =>
      _api.getSeasonDetails(tvId, season);
  Future<ExternalIds> getExternalIds(int id, String type) =>
      _api.getExternalIds(type, id);
  Future<String?> getImdbId(int id, String type) => _api.getImdbId(type, id);

  // ── Cloud: the shared Realtime Database ───────────────────────────────────
  /// Pull profiles + watchlist + progress for [uid] (`syncAllFromCloud`).
  Future<void> syncAllFromCloud(String uid) async => _sync?.syncAllFromCloud(uid);

  // ── Local: watchlist ──────────────────────────────────────────────────────
  Stream<List<WatchlistItem>> getWatchlist(String profileId, String ownerId) =>
      _db.watchlistStream(profileId, ownerId);

  Stream<bool> isInWatchlist(int id, String profileId, String ownerId) =>
      _db.watchlistStream(profileId, ownerId).map(
          (rows) => rows.any((r) => r.tmdbId == id));

  Future<void> addToWatchlist({
    required int tmdbId,
    required String profileId,
    required String ownerId,
    required String mediaType,
    required String title,
    String? posterPath,
    double voteAverage = 0,
    String releaseYear = '',
  }) async {
    final addedAt = DateTime.now().millisecondsSinceEpoch;
    await _db.addToWatchlist(WatchlistItemsCompanion.insert(
      tmdbId: tmdbId,
      profileId: profileId,
      ownerId: Value(ownerId),
      mediaType: mediaType,
      title: title,
      posterPath: Value(posterPath),
      voteAverage: Value(voteAverage),
      releaseYear: Value(releaseYear),
      addedAt: addedAt,
    ));
    await _sync?.uploadWatchlist(WatchlistItem(
      tmdbId: tmdbId,
      profileId: profileId,
      ownerId: ownerId,
      mediaType: mediaType,
      title: title,
      posterPath: posterPath,
      voteAverage: voteAverage,
      releaseYear: releaseYear,
      addedAt: addedAt,
    ));
  }

  Future<void> removeFromWatchlist(int id, String profileId, String ownerId) async {
    await _db.removeFromWatchlist(id, profileId, ownerId);
    await _sync?.removeWatchlist('$id', profileId, ownerId);
  }

  // ── Local: continue watching ──────────────────────────────────────────────
  /// Android parity: a finished movie (progress > 95%) drops out of the row;
  /// TV items and duration-less rows are always kept — see [keepInContinueWatching].
  Stream<List<ContinueWatchingData>> getContinueWatching(
          String profileId, String ownerId) =>
      _db.continueWatchingStream(profileId, ownerId).map((list) => list
          .where((item) => keepInContinueWatching(
                mediaType: item.mediaType,
                progressMs: item.progressMs,
                durationMs: item.durationMs,
              ))
          .toList());

  Future<ContinueWatchingData?> getContinueWatchingItem(
          int id, String profileId, String ownerId) =>
      _db.continueWatchingItem(id, profileId, ownerId);

  Future<void> upsertContinueWatching(ContinueWatchingCompanion item) async {
    await _db.upsertContinueWatching(item);

    final isTv = item.mediaType.value == 'tv';
    final s = item.season.present ? item.season.value : null;
    final e = item.episode.present ? item.episode.value : null;
    final p = item.progressMs.present ? item.progressMs.value : 0;
    final d = item.durationMs.present ? item.durationMs.value : 0;
    final profileId = item.profileId.value;

    if (isTv && s != null && e != null && d > 0 && _episodeProgressService != null) {
      await _episodeProgressService.saveProgress(
        profileId: profileId,
        tmdbId: item.tmdbId.value,
        season: s,
        episode: e,
        progressMs: p,
        durationMs: d,
        updatedAt: item.updatedAt.present ? item.updatedAt.value : null,
      );
    }

    final sync = _sync;
    if (sync == null) return;
    // Push the row *as stored* — a companion only carries what the caller set.
    final ownerId = item.ownerId.present ? item.ownerId.value : 'guest';
    final row = await _db.continueWatchingItem(item.tmdbId.value, profileId, ownerId);
    if (row != null) await sync.uploadProgress(row);
  }

  Future<void> removeFromContinueWatching(int id, String profileId, String ownerId) async {
    await _db.removeFromContinueWatching(id, profileId, ownerId);
    await _sync?.removeProgress('$id', profileId, ownerId);
  }

  // ── Local: profiles ───────────────────────────────────────────────────────
  Stream<List<Profile>> getProfiles(String ownerId) => _db.profilesStream(ownerId);

  Future<void> addProfile({
    required String id,
    required String ownerId,
    required String name,
    required int avatarColor,
  }) async {
    await _db.insertProfile(ProfilesCompanion.insert(
      id: id,
      ownerId: Value(ownerId),
      name: name,
      avatarColor: avatarColor,
    ));
    await _sync?.uploadProfile(
        Profile(id: id, ownerId: ownerId, name: name, avatarColor: avatarColor));
  }

  Future<void> deleteProfile(String id, String ownerId) async {
    await _db.deleteProfile(id, ownerId);
    await _sync?.deleteProfile(ownerId, id);
  }
}
