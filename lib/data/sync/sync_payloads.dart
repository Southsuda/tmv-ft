/// The shared-Realtime-Database contract.
///
/// Field names and shapes are copied from `SyncRepository.kt` (which the web
/// sibling also writes), so a Flutter client and the shipping Android/web apps
/// can share the same `profiles/{uid}`, `watchlists/{uid}/{profileId}` and
/// `continue_watching/{uid}/{profileId}` trees.
///
/// Everything here is pure — no Firebase types — so the wire format is unit
/// tested (`test/sync_payloads_test.dart`) without a project or a network.
library;

/// Profile avatar colours: the web app stores `color-1 … color-5`.
const Map<String, int> kWebProfileColors = {
  'color-1': 0xFFE50914,
  'color-2': 0xFF0071EB,
  'color-3': 0xFF00BA71,
  'color-4': 0xFFFFE8BA,
  'color-5': 0xFFBA00B4,
};

int webColorToAndroid(String? colorStr) =>
    kWebProfileColors[colorStr] ?? kWebProfileColors['color-1']!;

String androidColorToWeb(int colorInt) {
  for (final e in kWebProfileColors.entries) {
    if (e.value == colorInt) return e.key;
  }
  return 'color-1';
}

/// `auth.currentUser` → owner id. Kotlin: `if (user.isAnonymous) "admin" else uid`.
/// Kept here so the rule itself is testable, but see the note in
/// `auth_service.dart` — the app deliberately does not *sync* an anonymous
/// session, because that would write into the shared `admin` bucket.
String? ownerIdForUser({required String? uid, required bool isAnonymous}) {
  if (uid == null) return null;
  return isAnonymous ? 'admin' : uid;
}

// ── upload payloads ─────────────────────────────────────────────────────────

Map<String, Object?> watchlistPayload({
  required String mediaType,
  required String title,
  String? posterPath,
  double voteAverage = 0,
  String releaseYear = '',
  required int addedAt,
}) =>
    {
      'type': mediaType,
      'title': title,
      'posterPath': posterPath,
      'voteAverage': voteAverage,
      'releaseYear': releaseYear,
      'addedAt': addedAt,
    };

/// Progress is stored in **seconds** for the web app's benefit
/// (`SyncRepository.kt`: `progressMs / 1000`, `durationMs / 1000` with a floor
/// of 1). Season/episode/episodeTitle are only present for TV.
Map<String, Object?> progressPayload({
  required String mediaType,
  required String title,
  String? posterPath,
  required int updatedAt,
  required int progressMs,
  required int durationMs,
  int? season,
  int? episode,
  String? episodeTitle,
}) {
  final data = <String, Object?>{
    'type': mediaType,
    'title': title,
    'posterPath': posterPath,
    'timestamp': updatedAt,
    'progress': progressMs ~/ 1000 < 0 ? 0 : progressMs ~/ 1000,
    'duration': durationMs ~/ 1000 < 1 ? 1 : durationMs ~/ 1000,
    // Explicit unit. The legacy read heuristic guesses "minutes" for movie
    // values under 600, which misreads our own seconds (a 5-minute movie
    // position came back as 5 hours). Rows carrying this field are seconds.
    'progressUnit': 's',
    // Milliseconds as well. `progress` above is what the web app reads; this
    // keeps the exact playhead for clients that can use it, so a resume does
    // not lose the sub-second part on every cloud round trip.
    'progressMs': progressMs < 0 ? 0 : progressMs,
    'durationMs': durationMs < 1 ? 1 : durationMs,
  };
  if (season != null) data['season'] = season;
  if (episode != null) data['episode'] = episode;
  if (episodeTitle != null) data['episodeTitle'] = episodeTitle;
  return data;
}

Map<String, Object?> profilePayload({
  required String name,
  required int avatarColor,
  required int createdAt,
}) =>
    {
      'name': name,
      'color': androidColorToWeb(avatarColor),
      'createdAt': createdAt,
    };

// ── download parsing ────────────────────────────────────────────────────────

/// Cloud progress values arrive in mixed units (the shipping apps have written
/// all three over time), so they are normalised exactly like
/// `SyncRepository.syncProgressFromCloud`:
///  * 0 stays 0;
///  * ≥ 100 000 is already milliseconds;
///  * TV up to 100 000 is seconds (max 27 h);
///  * anything else under 600 is minutes (legacy), otherwise seconds.
int cloudProgressToMs(num? raw, {required bool isTv}) {
  final v = raw?.toInt() ?? 0;
  if (v <= 0) return 0;
  if (v >= 100000) return v;
  if (isTv) return v * 1000;
  if (v < 600) return v * 60000;
  return v * 1000;
}

/// Newest-wins rule for the cloud pull: the cloud copy of a row only replaces
/// the local one when it is at least as new. A stale cloud row (an early
/// upload that won the race against later local flushes, or a write from a
/// client that has not played since) must never overwrite newer local
/// progress — that is how a 57-minute position came back as a 57-second one
/// after a restart pull.
bool cloudProgressWins({required int cloudUpdatedAt, int? localUpdatedAt}) =>
    localUpdatedAt == null || cloudUpdatedAt >= localUpdatedAt;

class CloudWatchlistItem {
  const CloudWatchlistItem({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    this.posterPath,
    this.voteAverage = 0,
    this.releaseYear = '',
    required this.addedAt,
  });

  final int tmdbId;
  final String mediaType;
  final String title;
  final String? posterPath;
  final double voteAverage;
  final String releaseYear;
  final int addedAt;

  /// A blank title means the entry was written without metadata and has to be
  /// hydrated from TMDB (Kotlin does the same during the pull).
  bool get needsHydration => title.trim().isEmpty;
}

CloudWatchlistItem? parseCloudWatchlistItem(String key, Object? value) {
  final tmdbId = int.tryParse(key);
  if (tmdbId == null || value is! Map) return null;
  final map = value;
  final mediaType = (map['type'] as String?) ?? 'movie';
  return CloudWatchlistItem(
    tmdbId: tmdbId,
    mediaType: mediaType,
    title: (map['title'] as String?) ?? '',
    posterPath: map['posterPath'] as String?,
    voteAverage: (map['voteAverage'] as num?)?.toDouble() ?? 0,
    releaseYear: (map['releaseYear'] as String?) ?? '',
    addedAt: (map['addedAt'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch,
  );
}

class CloudProgressItem {
  const CloudProgressItem({
    required this.tmdbId,
    required this.mediaType,
    required this.title,
    this.posterPath,
    this.season,
    this.episode,
    this.episodeTitle,
    required this.progressMs,
    required this.durationMs,
    required this.updatedAt,
  });

  final int tmdbId;
  final String mediaType;
  final String title;
  final String? posterPath;
  final int? season;
  final int? episode;
  final String? episodeTitle;
  final int progressMs;
  final int durationMs;
  final int updatedAt;

  bool get needsHydration => title.trim().isEmpty;
  bool get needsEpisodeTitle =>
      mediaType == 'tv' && season != null && episode != null &&
      (episodeTitle ?? '').isEmpty;
}

CloudProgressItem? parseCloudProgressItem(String key, Object? value) {
  final tmdbId = int.tryParse(key);
  if (tmdbId == null || value is! Map) return null;
  final map = value;
  final mediaType = (map['type'] as String?) ?? 'movie';
  final isTv = mediaType == 'tv';
  // Rows written by this app (and the current Android build) declare their
  // unit. Web-written rows omit `progressUnit` but store seconds (`duration >=
  // 600`), so when duration is clearly in seconds, treat `progress` on the
  // same row as seconds too instead of misreading small values as minutes.
  final rawDuration = (map['duration'] as num?)?.toInt() ?? 0;
  final declaredSeconds = map['progressUnit'] == 's' || rawDuration >= 600;
  int toMs(num? raw) {
    final v = raw?.toInt() ?? 0;
    if (v <= 0) return 0;
    if (declaredSeconds) return v * 1000;
    return cloudProgressToMs(v, isTv: isTv);
  }

  final exactProgressMs = (map['progressMs'] as num?)?.toInt();
  final exactDurationMs = (map['durationMs'] as num?)?.toInt();
  final secProgressMs = toMs(map['progress'] as num?);
  final secDurationMs = toMs(map['duration'] as num?);

  // Another device (e.g. the web player) can update `progress`/`duration`
  // via a partial RTDB write without touching `progressMs`/`durationMs`.
  // Only trust the ms field for sub-second precision when it agrees with
  // the seconds field within 2 seconds.
  int pickMs(int? exactMs, int secMs) {
    if (exactMs != null &&
        exactMs > 0 &&
        (secMs <= 0 || (exactMs - secMs).abs() <= 2000)) {
      return exactMs;
    }
    return secMs;
  }

  return CloudProgressItem(
    tmdbId: tmdbId,
    mediaType: mediaType,
    title: (map['title'] as String?) ?? '',
    posterPath: map['posterPath'] as String?,
    season: isTv ? (map['season'] as num?)?.toInt() : null,
    episode: isTv ? (map['episode'] as num?)?.toInt() : null,
    episodeTitle: map['episodeTitle'] as String?,
    progressMs: pickMs(exactProgressMs, secProgressMs),
    durationMs: pickMs(exactDurationMs, secDurationMs),
    updatedAt: (map['timestamp'] as num?)?.toInt() ??
        DateTime.now().millisecondsSinceEpoch,
  );
}

class CloudProfile {
  const CloudProfile({
    required this.id,
    required this.name,
    required this.avatarColor,
  });

  final String id;
  final String name;
  final int avatarColor;
}

CloudProfile? parseCloudProfile(String id, Object? value, {required String ownerId}) {
  if (value is! Map) return null;
  return CloudProfile(
    id: id,
    name: (value['name'] as String?) ?? 'Profile',
    avatarColor: webColorToAndroid(value['color'] as String?),
  );
}
