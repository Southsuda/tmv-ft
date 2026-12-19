# TMovies — Flutter port (P0–P3: movies & TV)

A Flutter remake of the Android app in `../android` (`com.tmovies.app`), scoped to
movies and TV shows. Live TV, sports, IPTV portals and the updater are out of
scope — see `../FLUTTER_PLAN_MOVIES_TV.md`.

## Status: P0 (play path), P1 (catalog), P2 (player hardening) and P3 (settings, profiles, Firebase sync) verified on device

Verified on `emulator-5554` (Pixel-ish AVD, Android 16 / API 36). The full play path
was exercised against the **live** third-party embed:

```
[TMovies] start route: /player/27205/movie
[TMovies] continue-watching row written for 27205 (movie)
[TMovies] player URL built: https://vidfast.pro/movie/27205?server=Alpha&autoPlay=true&title=true
          &hideServer=true&fullscreenButton=false&nextButton=true&autoNext=true&theme=E50914&sub=en&startAt=0
[TMovies] ProgressBridge handler registered (channel TMoviesBridge)
[TMovies] webview load stop: https://vidfast.vc/movie/27205?...      ← vidfast.pro redirects to vidfast.vc
[TMovies] embed console: PlayerWebView: Progress tracking active     ← injected script ran in their page
[TMovies] progress script injected (expectedStart=0s)
[TMovies] bridge#3 progress 123456ms / 600000ms (s=0 e=0)            ← JS → Dart bridge
[TMovies] DB continue_watching upserted: 27205 progressMs=123456 durationMs=600000
```

## Layout

```
lib/
  core/            config, play_sources (source/server model), player_url_builder,
                   progress_script (the injected JS), settings_service, providers
  data/            models/tmdb_models, tmdb_api, db/app_db (Drift), repo/movie_repo,
                   repo/catalog_source (interface the controllers depend on),
                   repo/catalog_rules (pure search/discover rules)
  features/        home, search, discover, details, player, watchlist
  dev/             p1_selftest (on-device self-check, --dart-define=P1_SELFTEST=true)
  shared/          widgets (MovieCard/MovieRow/HeroCarousel/ContinueWatchingRow), logger
  app/             theme, router (go_router)
```

## P1 — the catalog surface

| Piece | Where | Behaviour ported from |
|---|---|---|
| Search tab | `features/search/` | 2-char minimum, 500 ms debounce, `search/multi` filtered to movie/TV + deduped, trending as "✨ Recommended for You" while empty |
| Discover | `features/discover/` | type / sort / genre / year filters (genre reloads and resets when the type changes), infinite paging that pre-loads 6 items before the end, `page`/`total_pages` tracking, dedupe on `${id}_${resolvedMediaType}` |
| Details extras | `features/details/` | "More Like This" = recommendations when non-empty else similar; Director (movie) / Created By (TV); movie collection row with a "Viewing" badge; `S1:E2 "Title" · 42m remaining` progress block; episode cards with still, play overlay and a "Continue" badge on the continuing episode |
| Watchlist | `features/watchlist/` | poster grid with rating/year and an explicit remove button; Drift-backed, survives restart |
| Home | `features/home/` | logo + search header, `▶️ Continue Watching` with a play shortcut and per-item remove, emoji row titles, "View All" → Discover with the row's own type/sort/genre |

Controllers are plain `ChangeNotifier`s that take a `CatalogSource`, so the search and
discover logic is unit-tested with a fake (no Dio, no Drift, no widget pumping):
`test/catalog_rules_test.dart` (pure rules) and `test/catalog_controllers_test.dart`
(debounce, stale-response guard, paging, dedupe, filter changes).

## P2 — player hardening

| Piece | Detail |
|---|---|
| Source switching | Vidfast ⇄ Vidcore from the player's top bar; the embed reloads on the other host without leaving the screen |
| Server picker | Per-source servers (`Alpha/Beta/Gamma/Delta`, `Premiere 4K/HDHub`); writes the same `preferred_server` / `preferred_vidcore_server` keys P3's Settings screen reads |
| Subtitle picker | English / Spanish / Russian / Hindi / French / Portuguese / None → the `sub=` param (`None` omits it) |
| UI hide timer | 3000 ms, or 5000 ms on Vidsuper; tap reveals and re-arms, and the embed's own `syncUiVisibility` messages reset it |
| Failure fallback | Main-frame WebView error, or 25 s without a page-finished → switch to the next *enabled* source, once per attempt; logs when the chain is exhausted |
| Auto-advance | A report at ≥ 98 % of the duration (`episodeFinished`) advances to the next episode — next in season, else first of the next season, skipping season 0 — writes the new episode to continue-watching and loads its URL |
| Episode-title cache | Season details cached per season number, reused for the top-bar label, the continue-watching row and the auto-advance boundary check |

The rules that decide *what happens next* are pure and unit-tested
(`test/player_p2_test.dart`): `nextEpisode`, `episodeFinished`, `nextEnabledSource`,
per-source server preferences, and the `serverOverride` in the URL contract.

`tool/p2_evidence.sh` drives the acceptance paths through their real code with
`--dart-define` hooks (`PLAYER_SWITCH_DEMO`, `PLAYER_AUTONEXT_DEMO`, `PLAYER_FALLBACK_DEMO`,
plus `PLAYER_SOURCE` / `PLAYER_SERVER`). The verifying run's captured player traces are in
`docs/shots/p2/trace-run.log`, and the script writes the unfiltered log per step to
`docs/shots/p2/trace-<step>.txt`. One finding worth keeping: **the embed does play video** — a run
reported `progressMs=90 durationMs=3805009` from the page's own `timeupdate`, and the player
clock was visible in the screenshot.

## P3 — settings, profiles, identity

| Piece | Detail |
|---|---|
| Settings | `features/settings/`: the twelve movies/TV keys (`autoplay`, `showTitle`, `subtitleLang`, `resumeBehavior`, `preferredSource`, `preferredServer`, `preferredVidcoreServer`, `hideServer`, `nextButton`, `autoNext`, `videoResizeMode`, `streamQuality`) under the same `SettingsManager` names and defaults, so the values are interchangeable with the shipping app |
| Profiles | `features/profiles/`: pick / create / delete, with the web app's `color-1 … color-5` avatar colours so the cloud copy renders the same everywhere |
| Identity | `features/auth/` + `core/auth_service.dart`: email/password sign-in, account creation, anonymous, sign-out. Firebase is optional — with no config the app is the same local `guest` it was before P3 |
| Sync | `data/sync/`: `SyncService` (interface) with a `FirebaseSyncService` and a logged `NoopSyncService`; `data/sync/sync_payloads.dart` holds the wire format (field names, seconds units, the cloud→ms normalisation, colour mapping) and is unit tested |
| Wiring | `MovieRepository` mirrors every write (watchlist add/remove, progress upsert/remove, profile create/delete) and exposes `syncAllFromCloud`; `main.dart` initialises Firebase and, like Kotlin's `SyncRepository`, pulls the cloud state as soon as a signed-in user appears |

Trees, shared with the Android and web apps:

```
profiles/{uid}/{profileId}            { name, color, createdAt }
watchlists/{uid}/{profileId}/{tmdbId} { type, title, posterPath, voteAverage, releaseYear, addedAt }
continue_watching/{uid}/{profileId}/{tmdbId}
                                      { type, title, posterPath, timestamp, progress, duration, season?, episode?, episodeTitle? }
```

`progress`/`duration` are **seconds** on the wire (the web app reads them that way); the pull
normalises the mixed units found in the wild (0 / ≥100 000 = ms / TV under 100 000 = s / movie under
600 = legacy minutes). Verified against the live project: `watchlists/…/27205` and
`continue_watching/…/1399` were written with the exact field names, and the pull rebuilt
`Game of Thrones S2E9 "Blackwater" 1234000ms` locally from `progress: 1234`.

`google-services.json` (registered for `com.tmovies.flutter` in project `tutv-15fa9`) is required in
`android/app/`; the build fails without it. `--dart-define=FIREBASE_SELFTEST=true` runs the
end-to-end check (see `lib/dev/firebase_selftest.dart`) and `tool/p3_evidence.sh` screenshots the
new screens.

## Contracts ported (see the plan for the full table)

- **TMDB**: same 14 endpoints, same query params (`language=en-US`,
  `append_to_response=release_dates` for movies / `content_ratings` for TV,
  `first_air_date.*` for TV discover vs `primary_release_date.*` for movies).
- **Player URL**: `core/player_url_builder.dart`, pinned by
  `test/player_url_builder_test.dart` (golden URLs per source × movie/TV × settings).
- **Progress/resume**: `core/progress_script.dart` — the Kotlin's injected JS kept
  verbatim, with a shim exposing the same `window.ProgressBridge` API over
  webview_flutter's JS channel. 30 s resume threshold, `Always`/`Ask` behaviour,
  10 s report cadence, force-seek rules and the false-start guard are all preserved.
- **DB**: Drift tables `profiles` / `watchlist` / `continue_watching` with the same
  columns and composite keys as the Android Room entities, so a future sync step
  maps 1:1 onto the existing Firebase RTDB paths.
- **Settings**: same key names and defaults as `SettingsManager.kt`.

## Run

```bash
flutter run -d emulator-5554

# jump straight to a route (useful for testing without tapping through the UI)
flutter run -d emulator-5554 --dart-define=START_ROUTE=/player/27205/movie

# catalog screens. NOTE: pass route args as separate defines — an `?a=b&c=d`
# query inside START_ROUTE is split by cmd.exe when flutter.bat runs on Windows.
flutter run -d emulator-5554 --dart-define=START_ROUTE=/search --dart-define=SEARCH_QUERY=batman
flutter run -d emulator-5554 --dart-define=START_ROUTE=/discover \
                            --dart-define=DISCOVER_TYPE=tv \
                            --dart-define=DISCOVER_SORT=vote_average.desc \
                            --dart-define=DISCOVER_GENRE=10759

# run the P1 self-check on launch: real repository + controllers + Drift file,
# logging P1 SELFTEST lines (see lib/dev/p1_selftest.dart)
flutter run -d emulator-5554 --dart-define=P1_SELFTEST=true

# P2 player paths (see tool/p2_evidence.sh for the scripted runs)
flutter run -d emulator-5554 --dart-define=START_ROUTE=/player/1399/tv \
    --dart-define=PLAYER_SWITCH_DEMO=true --dart-define=PLAYER_SERVER=Beta
flutter run -d emulator-5554 --dart-define=START_ROUTE=/player/1399/tv \
    --dart-define=PLAYER_AUTONEXT_DEMO=true
flutter run -d emulator-5554 --dart-define=START_ROUTE=/player/27205/movie \
    --dart-define=PLAYER_FALLBACK_DEMO=true

# P3: the Firebase round trip (auth -> push -> pull), then the new screens
flutter run -d emulator-5554 --dart-define=FIREBASE_SELFTEST=true
flutter run -d emulator-5554 --dart-define=START_ROUTE=/settings
flutter run -d emulator-5554 --dart-define=START_ROUTE=/profiles

# fire a synthetic bridge message 3 s after page load: proves JS → Dart → SQLite
# without depending on the third-party player rendering a <video>
flutter run -d emulator-5554 --dart-define=START_ROUTE=/player/27205/movie \
                            --dart-define=BRIDGE_SELFTEST=true
```

Launching an already-installed build (note: applicationId ≠ namespace, so the
component name is *not* `com.tmovies.flutter/.MainActivity`):

```bash
adb shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity
adb logcat -d | grep "\[TMovies\]"     # every step of the play path is logged
```

## Test

```bash
flutter test      # 87 tests: golden player URLs, continue-watching/resume rules,
                  # catalog rules, Search/Discover controllers, Discover scroll→paging,
                  # player P2 rules, P3 sync wire format
flutter analyze   # no errors/warnings; the remaining items are style lints

# evidence runs (build per deep-linked route, drive adb, assert + OCR each screenshot)
bash tool/p1_evidence.sh ; bash tool/p1_evidence2.sh ; bash tool/p1_evidence3.sh
bash tool/p2_evidence.sh ; bash tool/p3_evidence.sh
powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 docs/shots/p1-home.png
```

## Known deviations from the plan

1. **WebView plugin.** `flutter_inappwebview` (6.1.5 → `flutter_inappwebview_android`
   1.1.3) **cannot be built here**: its Gradle script calls
   `getDefaultProguardFile('proguard-android.txt')`, which the current AGP rejects
   (`no longer supported since it includes -dontoptimize`). Only its 1.2.0 betas are
   fixed. P0 therefore uses the official `webview_flutter`, which covers JS channel,
   `runJavaScript`, page-finished injection and
   `setMediaPlaybackRequiresUserGesture(false)`.
   **P2 (sports) needs request interception for the iframe sandbox/CORS work — that
   phase must revisit this choice** (beta, patched plugin, or a native platform channel).
2. **DNS-over-HTTPS** (OkHttp `DnsOverHttps`) is not ported — deferred, as agreed.
3. **Vidsuper** stays in the model but is disabled (`PlaySource.vidsuper.enabled = false`)
   because the domain is NXDOMAIN. It is still covered by a unit test for parity.
4. **No Firebase** in P0: writes go to Drift under `ownerId = "guest"`, exactly like
   the Android app before auth resolves.
5. `vidfast.pro` now **redirects to `vidfast.vc`** — the query contract survives the
   redirect, but the source list should move to remote config (plan P4) so the next
   host change is not a release.
