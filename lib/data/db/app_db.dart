/// Local database. Table/column layout copied from `data/local/Entities.kt`
/// (`profiles`, `watchlist`, `continue_watching`) so the Flutter app's rows are
/// drop-in compatible with the Android app's Room schema and the Firebase RTDB
/// payloads (`watchlists/{uid}/{profileId}/{tmdbId}`, …).
library;

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'app_db.g.dart';

class Profiles extends Table {
  TextColumn get id => text()();
  TextColumn get ownerId => text().withDefault(const Constant('guest'))();
  TextColumn get name => text()();
  IntColumn get avatarColor => integer()();

  @override
  Set<Column> get primaryKey => {id, ownerId};
}

class WatchlistItems extends Table {
  IntColumn get tmdbId => integer()();
  TextColumn get profileId => text()();
  TextColumn get ownerId => text().withDefault(const Constant('guest'))();
  TextColumn get mediaType => text()();
  TextColumn get title => text()();
  TextColumn get posterPath => text().nullable()();
  RealColumn get voteAverage => real().withDefault(const Constant(0))();
  TextColumn get releaseYear => text().withDefault(const Constant(''))();
  IntColumn get addedAt => integer()();

  @override
  Set<Column> get primaryKey => {tmdbId, profileId, ownerId};
}

class ContinueWatching extends Table {
  IntColumn get tmdbId => integer()();
  TextColumn get profileId => text()();
  TextColumn get ownerId => text().withDefault(const Constant('guest'))();
  TextColumn get mediaType => text()();
  TextColumn get title => text()();
  TextColumn get posterPath => text().nullable()();
  IntColumn get season => integer().nullable()();
  IntColumn get episode => integer().nullable()();
  TextColumn get episodeTitle => text().nullable()();
  TextColumn get episodeOverview => text().nullable()();
  IntColumn get progressMs => integer().withDefault(const Constant(0))();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  IntColumn get updatedAt => integer()();

  @override
  Set<Column> get primaryKey => {tmdbId, profileId, ownerId};
}

@DriftDatabase(tables: [Profiles, WatchlistItems, ContinueWatching])
class AppDb extends _$AppDb {
  AppDb() : super(_openConnection());

  /// In-memory instance for tests.
  AppDb.forTesting(super.executor);

  @override
  int get schemaVersion => 1;

  // ── watchlist ─────────────────────────────────────────────────────────────
  Stream<List<WatchlistItem>> watchlistStream(String profileId, String ownerId) =>
      (select(watchlistItems)
            ..where((t) => t.profileId.equals(profileId) & t.ownerId.equals(ownerId))
            ..orderBy([(t) => OrderingTerm.desc(t.addedAt)]))
          .watch();

  Future<bool> isInWatchlist(int tmdbId, String profileId, String ownerId) async {
    final row = await (select(watchlistItems)
          ..where((t) =>
              t.tmdbId.equals(tmdbId) &
              t.profileId.equals(profileId) &
              t.ownerId.equals(ownerId))
          ..limit(1))
        .getSingleOrNull();
    return row != null;
  }

  Future<void> addToWatchlist(WatchlistItemsCompanion item) =>
      into(watchlistItems).insertOnConflictUpdate(item);

  Future<void> removeFromWatchlist(int tmdbId, String profileId, String ownerId) =>
      (delete(watchlistItems)
            ..where((t) =>
                t.tmdbId.equals(tmdbId) &
                t.profileId.equals(profileId) &
                t.ownerId.equals(ownerId)))
          .go();

  // ── continue watching ─────────────────────────────────────────────────────
  Stream<List<ContinueWatchingData>> continueWatchingStream(
          String profileId, String ownerId) =>
      (select(continueWatching)
            ..where((t) => t.profileId.equals(profileId) & t.ownerId.equals(ownerId))
            ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)]))
          .watch();

  /// Every Continue Watching row for an owner, across profiles. Used by the
  /// cloud pull to snapshot local progress before its clear-and-replace.
  Future<List<ContinueWatchingData>> continueWatchingForOwner(String ownerId) =>
      (select(continueWatching)..where((t) => t.ownerId.equals(ownerId))).get();

  Future<ContinueWatchingData?> continueWatchingItem(
          int tmdbId, String profileId, String ownerId) =>
      (select(continueWatching)
            ..where((t) =>
                t.tmdbId.equals(tmdbId) &
                t.profileId.equals(profileId) &
                t.ownerId.equals(ownerId))
            ..limit(1))
          .getSingleOrNull();

  Future<void> upsertContinueWatching(ContinueWatchingCompanion item) =>
      into(continueWatching).insertOnConflictUpdate(item);

  Future<void> removeFromContinueWatching(
          int tmdbId, String profileId, String ownerId) =>
      (delete(continueWatching)
            ..where((t) =>
                t.tmdbId.equals(tmdbId) &
                t.profileId.equals(profileId) &
                t.ownerId.equals(ownerId)))
          .go();

  // ── profiles (P3) ─────────────────────────────────────────────────────────
  Stream<List<Profile>> profilesStream(String ownerId) =>
      (select(profiles)
            ..where((t) => t.ownerId.equals(ownerId))
            ..orderBy([(t) => OrderingTerm.asc(t.name)]))
          .watch();

  Future<void> insertProfile(ProfilesCompanion profile) =>
      into(profiles).insertOnConflictUpdate(profile);

  Future<void> deleteProfile(String id, String ownerId) => (delete(profiles)
        ..where((t) => t.id.equals(id) & t.ownerId.equals(ownerId)))
      .go();

  Future<void> replaceProfiles(String ownerId, List<ProfilesCompanion> newProfiles) {
    return transaction(() async {
      await (delete(profiles)..where((t) => t.ownerId.equals(ownerId))).go();
      await batch((b) {
        b.insertAllOnConflictUpdate(profiles, newProfiles);
      });
    });
  }

  // ── the three "clear this owner" calls the cloud pull needs
  //    (`SyncRepository.syncAllFromCloud` clears before replacing) ──────────
  Future<void> clearProfilesByOwner(String ownerId) =>
      (delete(profiles)..where((t) => t.ownerId.equals(ownerId))).go();

  Future<void> clearWatchlistByOwner(String ownerId) =>
      (delete(watchlistItems)..where((t) => t.ownerId.equals(ownerId))).go();

  Future<void> clearContinueWatchingByOwner(String ownerId) =>
      (delete(continueWatching)..where((t) => t.ownerId.equals(ownerId))).go();

  /// Per-profile variants: the pull replaces one profile's documents at a time.
  Future<void> clearWatchlistByOwnerProfile(String ownerId, String profileId) =>
      (delete(watchlistItems)
            ..where((t) =>
                t.ownerId.equals(ownerId) & t.profileId.equals(profileId)))
          .go();

  Future<void> clearContinueWatchingByOwnerProfile(
          String ownerId, String profileId) =>
      (delete(continueWatching)
            ..where((t) =>
                t.ownerId.equals(ownerId) & t.profileId.equals(profileId)))
          .go();
}

LazyDatabase _openConnection() => LazyDatabase(() async {
      final dir = await getApplicationDocumentsDirectory();
      final file = File(p.join(dir.path, 'tmovies.sqlite'));
      return NativeDatabase.createInBackground(file);
    });
