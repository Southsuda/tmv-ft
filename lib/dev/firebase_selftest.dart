/// P3 self-check — proves the Firebase path end to end on the device.
///
/// Enabled with `--dart-define=FIREBASE_SELFTEST=true`. It uses one throwaway
/// account (`tmovies.port.selftest@example.com`) in the shared project, so the
/// run is repeatable: the first launch creates it, later ones sign in.
///
/// What it checks, in order:
///   1. Firebase initialises with the project/database from google-services.json
///   2. auth: sign-up (or sign-in) succeeds and yields the owner id
///   3. real repository writes reach `watchlists/{uid}/{profileId}` and
///      `continue_watching/{uid}/{profileId}`
///   4. the values on the wire are the seconds-based payload the web app reads
///   5. `syncAllFromCloud` pulls them back into local Drift
///   6. the test documents are removed again (the account and profile stay)
library;

import 'package:drift/drift.dart' show Value;
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/providers.dart';
import '../data/db/app_db.dart';
import '../data/sync/sync_payloads.dart';
import '../shared/logger.dart';

const String kSelfTestEmail = 'tmovies.port.selftest@example.com';
const String kSelfTestPassword = 'flutterselftest123';

Future<void> runFirebaseSelfCheck(ProviderContainer container) async {
  final auth = container.read(authServiceProvider);
  final db = container.read(appDbProvider);
  log('FIREBASE SELFTEST === start ===');

  if (auth == null) {
    log('FIREBASE SELFTEST FAIL: no auth service — Firebase did not initialise');
    return;
  }

  // ── 1 + 2. auth ───────────────────────────────────────────────────────────
  String? uid;
  try {
    try {
      uid = (await auth.signUp(kSelfTestEmail, kSelfTestPassword)).uid;
      log('FIREBASE SELFTEST auth: created the test account, uid=$uid');
    } catch (e) {
      log('FIREBASE SELFTEST auth: sign-up said "$e" — falling back to sign-in');
      uid = (await auth.signIn(kSelfTestEmail, kSelfTestPassword)).uid;
      log('FIREBASE SELFTEST auth: signed in, uid=$uid');
    }
  } catch (e) {
    log('FIREBASE SELFTEST auth FAIL: $e');
    return;
  }
  if (uid == null) {
    log('FIREBASE SELFTEST FAIL: auth produced no uid');
    return;
  }

  final state = auth.current;
  log('FIREBASE SELFTEST session: uid=$uid ownerId=${state.ownerId} '
      'canSync=${state.canSync} anonymous=${state.isAnonymous}');

  // The repository instance for a syncing session (movieRepoProvider watches the
  // auth state, so this is the sync-enabled one).
  final repo = container.read(movieRepoProvider);
  const profileId = 'selftest-profile';
  log('FIREBASE SELFTEST profileId=$profileId syncEnabled=${repo.syncEnabled}');

  // The pull walks the *cloud* profile list, so the profile has to exist there
  // first — otherwise the watchlist/progress written under its id are orphaned
  // (that is exactly why the first version of this check read back 0 rows).
  try {
    await repo.addProfile(
      id: profileId,
      ownerId: uid,
      name: 'SelfTest',
      avatarColor: webColorToAndroid('color-2'),
    );
    log('FIREBASE SELFTEST profile uploaded: profiles/$uid/$profileId');
  } catch (e) {
    log('FIREBASE SELFTEST profile upload FAIL: $e');
  }

  // ── 3. write through the real repository ──────────────────────────────────
  try {
    await repo.addToWatchlist(
      tmdbId: 27205,
      profileId: profileId,
      ownerId: uid,
      mediaType: 'movie',
      title: 'Inception',
      posterPath: '/9gk7adHYeDvHkCSEqAvQNLV5Uge.jpg',
      voteAverage: 8.4,
      releaseYear: '2010',
    );
    await repo.upsertContinueWatching(ContinueWatchingCompanion.insert(
      tmdbId: 1399,
      profileId: profileId,
      ownerId: Value(uid),
      mediaType: 'tv',
      title: 'Game of Thrones',
      season: const Value(2),
      episode: const Value(9),
      episodeTitle: const Value('Blackwater'),
      progressMs: const Value(1234567),
      durationMs: const Value(3266000),
      updatedAt: DateTime.now().millisecondsSinceEpoch,
    ));
    log('FIREBASE SELFTEST wrote watchlist + progress through the repository');
  } catch (e) {
    log('FIREBASE SELFTEST write FAIL: $e');
  }

  // ── 4. what actually landed in the cloud ──────────────────────────────────
  final ref = FirebaseDatabase.instance.ref();
  try {
    final w = await ref
        .child('watchlists')
        .child(uid)
        .child(profileId)
        .child('27205')
        .get();
    log('FIREBASE SELFTEST cloud watchlists/$uid/$profileId/27205 '
        'exists=${w.exists} value=${w.value}');
    final c = await ref
        .child('continue_watching')
        .child(uid)
        .child(profileId)
        .child('1399')
        .get();
    log('FIREBASE SELFTEST cloud continue_watching/$uid/$profileId/1399 '
        'exists=${c.exists} value=${c.value}');
    if (c.value is Map) {
      final m = c.value as Map;
      log('FIREBASE SELFTEST wire units: progress=${m['progress']} '
          'duration=${m['duration']} (seconds, from 1234567ms/3266000ms)');
    }
  } catch (e) {
    log('FIREBASE SELFTEST cloud read FAIL: $e '
        '(database rules may not permit this user)');
  }

  // ── 5. round trip back into local Drift ───────────────────────────────────
  try {
    // Clear the local copies first so the pull is what puts them back.
    await db.clearWatchlistByOwner(uid);
    await db.clearContinueWatchingByOwner(uid);
    await db.clearProfilesByOwner(uid);
    await repo.syncAllFromCloud(uid);

    final local = await db.watchlistStream(profileId, uid).first;
    final progress = await db.continueWatchingStream(profileId, uid).first;
    final profiles = await db.profilesStream(uid).first;
    final titles = local.map((e) => '${e.title} ${e.releaseYear}').join(', ');
    final progressText = progress
        .map((e) =>
            '${e.title} S${e.season}E${e.episode} "${e.episodeTitle}" ${e.progressMs}ms')
        .join(', ');
    final profileText =
        profiles.map((p) => '${p.name}/${p.avatarColor}').join(', ');
    final ok = profiles.any((p) => p.name == 'SelfTest') &&
        local.length == 1 &&
        progress.length == 1;
    log('FIREBASE SELFTEST after pull: watchlist=${local.length} [$titles] '
        'continue_watching=${progress.length} [$progressText]');
    log('FIREBASE SELFTEST local profiles (owner=$uid): $profileText '
        '-> ${ok ? 'ROUND TRIP OK' : 'ROUND TRIP MISMATCH'}');
  } catch (e) {
    log('FIREBASE SELFTEST pull FAIL: $e');
  }

  // ── 6. tidy up the test documents and the local copies ────────────────────
  try {
    await ref.child('profiles').child(uid).remove();
    await ref.child('watchlists').child(uid).remove();
    await ref.child('continue_watching').child(uid).remove();
    await db.clearProfilesByOwner(uid);
    await db.clearWatchlistByOwner(uid);
    await db.clearContinueWatchingByOwner(uid);
    log('FIREBASE SELFTEST removed the test documents under $uid '
        '(profiles, watchlists, continue_watching) and the local copies');
  } catch (e) {
    log('FIREBASE SELFTEST cleanup failed: $e');
  }

  await auth.signOut();
  log('FIREBASE SELFTEST signed out again');
  log('FIREBASE SELFTEST === done ===');
}
