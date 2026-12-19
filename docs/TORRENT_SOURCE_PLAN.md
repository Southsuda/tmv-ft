# Torrent source — implementation plan

Status: **SHIPPED 2026-10-24** — built, unit-tested, and verified on the OnePlus
(`3B15CQ0147B00000`) end to end. What it actually cost and what broke is in
[§10](#10-what-shipped-and-what-the-device-taught-us); the rest of this file is the
plan it was built from, kept because the reasoning still holds.

Grounded in the shipped `Downloads/playtorrio.apk` (read with REA:
`inspect_dart_aot` + string mining) because the upstream repo is down.

---

## 0. What PlayTorrio actually does (recovered from the APK, not guessed)

| Fact | Evidence |
| --- | --- |
| The engine is **TorrServer**, a Go binary shipped *inside the APK* as a fake native lib | `lib/arm64-v8a/libtorrserver.so`, 64,069,528 B, ELF arm64, linked against `/system/bin/linker64` (so it is a dynamic Go binary built for Android) |
| Torrent backend is anacrolix/torrent | strings `github.com/anacrolix/torrent@v1.59.1/{client,tracker,dht,mse,storage}.go` — DHT, MSE encryption, uTP, HTTP+UDP trackers, BEP40/BEP14 |
| It runs as a **subprocess on loopback**, not in-process | `torrserver.pid`, `/torrserver_data`, `Failed to find an available local TCP port for TorrServer`, `Listening and serving HTTP on %s` |
| Playback is a local HTTP URL with byte ranges | `/stream?link=` in the Dart side; TorrServer routes `/stream`, `/play/{hash}/{id}`, `/playlist`, `/playlistall/all.m3u`, `/echo`, `/settings`, `/torrents`, `/torrent/upload`, `/shutdown`, `/stat` |
| Tunables exposed by TorrServer's `BTSets` | `CacheSize`, `Preload`, `PreloadSize`, `UseDisk`, `TorrentsSavePath`, `ReaderReadAHead`, `ConnectionsLimit`, `DownloadRateLimit`, `UploadRateLimit`, `PeersListenPort`, `RetrackersMode` |
| Torrent search comes from **Knaben + TorrentGalaxy**, with Torrentio as another source | `knaben.org/search/<q>/0/1/seeders`, `torrentgalaxy.info/get-posts/keywords:`, `Torrentio`, and debrid services (RD/AD/Premiumize/TorBox/Debrid-Link) as the no-P2P alternative |
| File inside the torrent is auto-picked, then handed to the player as `…/stream?link=<hash>&index=<fileIdx>` | `No suitable media file found in torrent`, `Selected file #…`, `TorrentFileStat(id: …` |
| Their UI vocabulary (reuse it, users know it) | `BUILT-IN TORRENT`, `Built-in P2P Torrent Source`, `Seeders Filter`, `Connecting to swarm peers…`, `Fetching torrent metadata & peers…`, `Copy Magnet Link`, and the toggle-off dialog: *"Would you like to turn off the built-in PlayTorrio P2P torrent source and use only direct HTTP streaming?"* |
| Live stats are first-class, not decoration | `TorrentStats{speedMbps, activePeers, totalPeers, cachePercent, loadedBytes, totalBytes}`, polled at 1 Hz while playing |

**The upstream plugin is dead** (`github.com/ayman708-UX/torrserver_flutter` → 404, release binaries →
404). Its build.gradle downloads `torrserver-android-arm64.zip` from those releases, so
`torrserver_flutter: ^0.0.x` **cannot build today**. The working binary, however, is sitting in the
APK we already have.

---

## 1. Architecture (three layers, only one of them new to us)

```
Details screen ──Play──▶ TorrentPickerScreen        (new)
                             │  picks one TorrentRelease
                             ▼
                    TorrentEngine (new, Dart)        ── starts ──▶ libtorrserver.so
                             │                                   (subprocess, loopback)
                             │  add magnet / wait for files
                             │  select file (SxxEyy, largest)
                             ▼
                    http://127.0.0.1:<port>/stream?link=<hash>&index=<n>
                             ▼
                    DirectPlayerScreen / PlayerSurface   (existing, unchanged)
```

Why the last box is free: `PlayerSurface` already plays any URL mpv can GET, and mpv issues HTTP
Range requests — which is exactly TorrServer's streaming contract. Torrent playback inherits the
player we already hardened (resume controller, source menu, progress persistence) instead of
forking a second player.

---

## 2. Engine: vendor the binary, own the client

**Decision: do not use `torrserver_flutter`.** It cannot be fetched, it pulls an unmaintained
Firebase-era build chain, and its one useful trick (a Go binary named `libtorrserver.so` inside
`jniLibs`) is four lines of Gradle and one `Process.start`.

### 2.1 Ship the binary

```
android/app/src/main/jniLibs/arm64-v8a/libtorrserver.so   (64.1 MB, from the APK)
```

Android extracts `jniLibs` `.so` files into `nativeLibraryDir` with exec permission **only when the
APK is built with `extractNativeLibs=true`** — that single attribute is why PlayTorrio's plugin
manifest sets it. We must set it too (`android:extractNativeLibs="true"` on `<application>`, or
`packaging { jniLibs { useLegacyPackaging = true } }`), then:

```dart
final bin = File('${context.applicationInfo.nativeLibraryDir}/libtorrserver.so');
final proc = await Process.start(bin.path, ['-p', '$port', '-d', '$dataDir', '--path', '$dataDir']);
```

- ABI: arm64 only, matching `--target-platform android-arm64`. (x86_64 for the emulator is optional;
  the AVD is `Prototype_Phone_API36` and would need it if we test there — phone testing is better.)
- Provenance: record the SHA-256 and the fact it came out of `playtorrio.apk` version `1.3.x` in
  `android/app/src/main/jniLibs/README.md`, plus `tool/extract-torrserver.sh` that re-extracts it from
  a given APK. That way the blob is reproducible instead of magic.
- **Licence:** TorrServer is GPL-3.0. Running it as a separate process is mere aggregation (PlayTorrio
  documents the same position), but redistribution still needs the licence text and a source pointer.
  Ship `NOTICE-torrserver.md` + keep the binary's version from `/echo`. This is a personal build, so
  the practical requirement is: don't hide where it came from.

### 2.2 `lib/data/torrent/torrserver_client.dart` (~250 lines, no plugin)

| Method | Endpoint | Notes |
| --- | --- | --- |
| `start()` | spawn + poll `/echo` | free port via a `ServerSocket.bind(loopback, 0)` probe, then close it; health-check every 100 ms up to 10 s; kill any stale pid from `torrserver.pid` first |
| `addMagnet(magnet)` | `POST /torrents` (`{"action":"add","link":…,"save_to_db":false}`) | returns hash |
| `files(hash)` | `GET /torrents?action=get&hash=…` | poll every 300 ms until `file_stats` non-empty, 45 s cap |
| `streamUrl(hash, index)` | `http://127.0.0.1:$port/stream?link=$hash&index=$index` | this is what the player gets |
| `stats(hash)` | same `get` | speed / peers / cache % for the HUD |
| `drop(hash)` | `POST /torrents` `{"action":"drop"}` | on player dispose — stops seeding |
| `settings()` / `setSettings()` | `/settings` | `CacheSize`, `UseDisk`, `Preload` |
| `stop()` | `POST /shutdown` + `Process.kill` | |

Lifecycle: start lazily on first torrent play, `drop` on player dispose, `stop` when the app goes to
background with nothing playing. A `foregroundService` is **out of scope for v1** (PlayTorrio has one
for background playback; we can add it later without touching the picker).

---

## 3. Metadata: two sources, both structured, both pure-parseable

### 3.1 Torrentio (primary — one request, IMDb keyed)

```
GET https://torrentio.strem.fun/stream/movie/tt1375666.json      (verified 200, 58 KB, 95 results)
GET https://torrentio.strem.fun/stream/series/tt0903747:1:1.json
```

Each stream is exactly what the picker needs:

```json
{ "name": "Torrentio\n4k HDR",
  "title": "Inception 2010 PROPER Bluray 2160p AV1 HDR10 …-UH [UserHEVC]\n👤 281 💾 8.91 GB ⚙️ 1337x",
  "infoHash": "2849211f150e966ef7924f43aec22727a644e10d",
  "fileIdx": 0,
  "behaviorHints": { "filename": "Inception.2010…mkv", "bingeGroup": "torrentio|4k|BluRay|10bit|HDR" } }
```

Quality comes from `name`/`bingeGroup`, seeders/size/provider from the emoji-packed `title`, and
`infoHash` + `fileIdx` are already the stream contract — no magnet parsing needed.

### 3.2 Knaben API (fallback — numeric fields, verified today)

```
POST https://api.knaben.org/v1  {"query":"Inception 2010","search_type":"100%",…,"order_by":"seeders"}
→ hits[]: {bytes, liveSeeders, livePeers, magnetUrl, hash, category, date, grabs}
```

Real numbers instead of emoji parsing, and it survives when IMDb ids are missing. TorrentGalaxy HTML
scraping is **not** ported: it is a regex against a hostile page and PlayTorrio itself has two layers
of try/catch around it.

### 3.3 The pure layer (this is where the tests live)

`lib/data/torrent/torrent_release.dart`

```dart
class TorrentRelease {
  final String title, infoHash, provider, fileName;
  final int? fileIdx, seeders, height;
  final int? sizeBytes;
  final bool hdr, remux;
  final String magnet;      // built from infoHash + tracker list when the source has no magnet
}

TorrentRelease? parseTorrentioStream(Map<String, dynamic> json);   // pure
List<TorrentRelease> parseKnabenHits(Map<String, dynamic> json);   // pure
String buildMagnet(String hash, {String? name});                   // pure
List<TorrentRelease> rankReleases(List<TorrentRelease> all, {required int minSeeders, int? maxHeight, int? maxSizeGb});
```

`rankReleases` reuses the existing `ReleaseParser` + `RankOptions` idea from the direct-stream path so
"4K remux, 0 seeders, 29 GB" sorts last by default, and honours the user's existing
`maxSizeGb`/`maxHeight` settings.

---

## 4. UI

### 4.1 `TorrentPickerScreen` (`lib/features/torrent/torrent_picker_screen.dart`)

Opened by **Play** when the torrent source is enabled. One list, no nested menus.

```
┌ Torrent  ·  Inception (2010)                                    [x] ┐
│  ⚠ Seeding exposes your IP to the swarm. …            (one-time)  │
├───────────────────────────────────────────────────────────────────┤
│  4K  HDR     8.91 GB   👤 281    1337x        [ Play ]            │
│  1080p       2.14 GB   👤 1.2k   Torrentio    [ Play ]            │
│  1080p REMUX 24.6 GB   👤  12    ThePirateBay [ Play ]            │
└───────────────────────────────────────────────────────────────────┘
   Filters: [Seeders ≥ 5] [Max 4K] [Sort: Seeders ▾]     56 releases
```

- Row: quality badge (reuse `splitQuality()` from `stream_scraper.dart`), size, seeders, provider,
  and the filename as the subtitle (that is the thing that tells you if it is a CAM).
- Sort options mirror PlayTorrio's vocabulary: `Seeders`, `Size`, `Quality`, `Newest`.
- Filter chips: min seeders (default 5), max height, max size — persisted.
- Zero-seeder releases are shown but disabled with `0 seeders · may not start` (PlayTorrio hides them;
  showing them disabled is more honest and costs nothing).
- States: loading skeleton → results (with a `Could not reach the trackers` retry) → empty
  (`No torrents found for this title` + "Use streams instead") → resolving
  (`Fetching torrent metadata & peers…` with a spinner, then file selection line).
- Bottom action: **"Use streams instead"** → the existing `DirectPlayerScreen` flow, one tap, no
  back-navigation dance. This keeps the torrent picker from becoming a dead end when a swarm is dead.

### 4.2 Two entry points, on purpose

1. **Play** → picker, when `torrentEnabled` (what you asked for).
2. **The existing server menu** in `DirectPlayerScreen` gets a `Torrent` row at the top, so a title
   already playing from a stream can switch into a torrent without backing out.

### 4.3 While playing

A small stats chip in the top bar (only on torrent playback): `12.4 MB/s · 34 peers · 62% buffered`,
fed by `stats(hash)` at 1 Hz. This is the only honest signal that a dead swarm is a dead swarm —
without it "it's buffering" is indistinguishable from "it's broken".

---

## 5. Settings + the warning you asked for

`Settings → Playback → Torrent source`

- **Toggle, default OFF.** Turning it **on** opens a blocking sheet that must be acknowledged:

  > **Torrent streaming**
  > This uses peer-to-peer BitTorrent. Your IP address is visible to other peers in the swarm, and
  > your ISP can send you copyright notices for what you download. Content comes from third parties,
  > not from this app. Data usage and battery drain will be higher than streaming.
  > [ ] I understand
  > **Enable** (disabled until the box is ticked) · Cancel

- Turning it **off** asks the PlayTorrio question, adapted: *"Turn off torrent streaming and use
  direct HTTP streams only? Active downloads will stop."*
- Related knobs (collapsed under "Advanced"): `Min seeders` (5), `Cache size` (256 MB),
  `Keep in memory vs write to disk` (`UseDisk`), `Download limit` (unlimited), `Max torrent size`
  (defaults to the existing `maxSizeGb`).
- Persisted through `settings_service.dart` like every other playback setting, so
  `PlaybackSettings` stays the single source of truth and the tests keep working.

---

## 6. Android bits that will bite

- `android:extractNativeLibs="true"` — without it the binary cannot be executed (see §2.1).
- Manifest: add `WAKE_LOCK` (and `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PLAYBACK` only if
  we add the service later). `INTERNET` already present.
- Loopback HTTP: **already allowed** — `network_security_config.xml` sets
  `cleartextTrafficPermitted="true"` for the IPTV portals, so `127.0.0.1:port` needs no change.
- Peers listen port: leave TorrServer's default (`PeersListenPort`), do **not** try to open it on the
  router. Inbound peers help speed; without it the swarm still works outbound.
- Play a 4K remux and the phone gets hot; that is physics, not a bug. Mention it in the warning copy
  ("battery drain").

---

## 7. Build order (each step ends in something verifiable)

| # | Step | Done when |
| --- | --- | --- |
| 1 | **Spike** — extract `libtorrserver.so`, drop into `jniLibs`, one throwaway screen that spawns it and prints `/echo` | logcat shows `TorrServer 1.x` from `http://127.0.0.1:<port>/echo` on the OnePlus; APK size delta measured |
| 2 | `torrserver_client.dart` + `addMagnet`/`files`/`streamUrl` | a known-good magnet (Sintel, 1 seeder) yields a `/stream` URL that mpv plays for 30 s |
| 3 | `torrent_release.dart` + parsers + `rankReleases` + tests | `flutter test` green; Torrentio and Knaben fixtures parsed from saved JSON (no network in tests) |
| 4 | `TorrentPickerScreen` + Play wiring | tapping Play shows the list; tapping a row starts playback; "Use streams instead" returns to the old flow |
| 5 | Settings toggle + warning sheet + persistence | toggle off by default; cannot enable without acknowledging; survives restart |
| 6 | Stats chip + drop-on-exit | stats move; leaving the player stops the swarm (`/torrents` list empty, no seeding) |
| 7 | Resume/seek sanity | the existing `ResumeController` works against `/stream` (Range requests land); a far-forward seek buffers instead of wedging |

Steps 1 and 2 are the only real unknowns. If TorrServer will not start from `nativeLibraryDir` on
this device, everything above is moot — so step 1 happens before any UI work.

---

## 8. Risks, stated plainly

| Risk | Mitigation |
| --- | --- |
| **ISP / rights notices** — P2P exposes the IP | off by default, explicit acknowledgement, no auto-play of torrents, stats chip shows it is P2P, drop the torrent on exit |
| Dead swarms (`0 seeders`) look like a broken app | seeders shown per row, dead rows disabled, min-seeders filter, "Use streams instead" always one tap away |
| APK grows ~20–25 MB compressed (61 MB unpacked) | arm64 only; measure at step 1; if unacceptable, ship the binary as a first-run download instead (adds a network dependency — not recommended) |
| TorrServer is GPL-3.0 | subprocess = aggregation on Android; ship licence + source pointer + the `/echo` version |
| Binary provenance is an APK inside `Downloads` | `tool/extract-torrserver.sh` + recorded SHA-256 in `jniLibs/README.md` |
| 4K remux → RAM/heat/stutter | `CacheSize` 256 MB default, `UseDisk` option, quality filter, and the honesty of the stats chip |
| Tracker/DNS blocking by the ISP | DHT + UDP trackers already in the engine; Knaben/Torrentio over HTTPS |
| Resume on a torrent is not the same as resume on HTTP | the seek becomes a Range request TorrServer must fetch piece-by-piece; verify at step 7, and fall back to "start from 0 with a toast" if a swarm cannot serve the offset |

---

## 9. What I need from you before step 1

1. **Binary:** extract the engine from `Downloads/playtorrio.apk` (fast, proven on this device) or try
   to build TorrServer from source with Go (clean, but Go is not installed here and the source repo's
   status is unknown)? *Recommended: extract, and record provenance.*
2. **Picker on Play:** should Play always open the picker when torrents are on, or should there be a
   "remember my last choice" (streams vs torrents) so a quick watch does not cost an extra screen?
3. **APK size:** is ~+20–25 MB acceptable, or should the engine be a one-time in-app download?
4. **Background playback:** v1 stops the torrent when you leave the player (no foreground service) —
   acceptable, or does it need to keep seeding/playing with the screen off?

---

## 10. What shipped, and what the device taught us

### Files

| Path | What it is |
| --- | --- |
| `android/app/src/main/jniLibs/arm64-v8a/libtorrserver.so` | the engine, 64,069,528 B, sha256 `7197030d…cdf4913`, extracted from `playtorrio.apk` (`tool/extract-torrserver.sh`) |
| `android/app/src/main/jniLibs/README.md` | provenance, licence, and the two Gradle/manifest flags it needs |
| `lib/data/torrent/torrserver.dart` | engine lifecycle + REST (`/echo`, `/torrents`, `/settings`, `/stream`, `/shutdown`), file picking |
| `lib/data/torrent/torrent_release.dart` | model + Torrentio/Knaben parsers + filters/sort/dedupe + magnet builder + `pickTorrentFile` |
| `lib/data/torrent/torrent_catalog.dart` | the search: Torrentio (IMDb) and Knaben (JSON) concurrently, merged |
| `lib/data/torrent/torrent_memory.dart` | "which torrent was this title last played from", per episode |
| `lib/features/torrent/torrent_picker_screen.dart` | the picker + the resume mode |
| `android/.../MainActivity.kt` | `nativeLibraryDir` + `registerTorrentPid` (kill the child in `onDestroy`) |
| `lib/app/router.dart` | `_PlayerDispatcher` opens the picker when torrents are on, resume-first |
| `lib/features/player/direct_player_screen.dart` | `torrentUrl/torrentHash/torrentLabel` — plays it on the normal native path, stats chip, drop on exit |
| `test/torrent_release_test.dart` | 26 cases: both parsers, filters, sorts, dedupe, file picking, JSON round trip |

### Decisions as built (your answers)

1. **Engine extracted from the APK**, provenance recorded, `tool/extract-torrserver.sh` to redo it.
2. **Resume-first, picker otherwise.** `TorrentMemory` remembers the release per title *and per episode*;
   Play goes straight back into that swarm, and the resolving screen offers "Choose another" / "Use streams".
3. **Bundled** — the APK grew 63.9 MB → **52.1 MB** (`useLegacyPackaging` compresses the engine, and this
   build is arm64-only; the number moved down, not up).
4. **No foreground service.** Leaving the player drops the torrent; leaving the app kills the engine.

### Device evidence

```
torrentio: 122 stream(s) for /stream/movie/tt0133093.json
knaben: 59 release(s) for "The Matrix 1999"
torrent search: 163 release(s) from Torrentio+Knaben
torrent engine: starting …/lib/arm64/libtorrserver.so -p 37623 -d …/files/torrserver
torrent engine: TorrServer MatriX.144 on port 37623
torrent engine: cache 256 MB
torrent engine: added d7a46713eaee18c746b3254b7d1492a50fd9d6ce
torrent picker: playing d7a467… file #4 "The.Matrix.1999.1080p.BrRip.x264.YIFY.mp4" (1.9 GB) from ThePirateBay
native player open: http://127.0.0.1:37623/stream?link=d7a467…&index=4&play
direct player: progress persisted 6840ms → 16850 → 26860 → … (8,177,905 ms total)
```
Stats chip OCR'd off a screenshot mid-playback: `17.8 MB/s · 25p`. Second run, from the remembered
torrent with `history=66858ms`:

```
native player open: http://127.0.0.1:46581/stream?…&index=4&play startAt=66858ms
native resume: watching (wanted 66858ms, mpv start=66s)
native player resume ok from mpv start (66858ms of 66858ms)
```

So a torrent resume is a Range request at the offset, mpv's `start` is honoured by TorrServer exactly
as it is by the HLS sources, and the resume controller needs no special case. The settings gate was
verified by hand: **Enable stays disabled until the acknowledgement box is ticked**, and prefs show
`torrent_enabled=true`, `torrent_warning_acknowledged=true` only afterwards.

### Pitfalls that cost time

- **A release build prints no `[TMovies]` logs** on this phone (Dart `print`/`debugPrint` is dropped in
  release). Verify torrent behaviour with the debug build + logcat, and release with screenshots/OCR.
- **`uiautomator dump` never becomes idle on the profile gate** (continuous animation → "could not get
  idle state"), so coordinates have to come from the screenshot. `tool/ocr_boxes.ps1` was added for
  exactly this: it prints every OCR word with its centre, i.e. the tap target.
- **Android does not reap a process's children.** An engine left by a crashed/exited app kept running
  (and kept its swarm) through `am force-stop`; a signal from another process was refused by policy.
  Fixed with three layers: Kotlin `onDestroy` kill, a `{pid, port}` record, and `/shutdown` over HTTP at
  the next start. Verified: back-press exit → `ps` shows no `libtorrserver.so`.
- **TorrServer's `/settings` is read-modify-write**: POSTing a partial `sets` object zeroes every other
  field, so the cache is set by GET-ing the whole object and writing it back.
- **Torrentio's `fileIdx` is 0-based, TorrServer's `index` is 1-based** — never pass one through as the
  other. The picker resolves the file by its `behaviorHints.filename` (falling back to SxxEyy, then the
  largest video) so the index is derived from the engine's own file list.

---

## 11. More indexers (2026-10-24, later the same day)

Asked for "more torrent sources like yts/yify or 1337x". The reference was
`sayem314/torrent-indexer` (Node, MIT) — a scraper covering 1337x, EZTV, LimeTorrents, RARBG,
SkyTorrents, TPB, TorrentProject, YTS and Zooqle. What actually survived contact with this phone:

| Source | Verdict | Why |
| --- | --- | --- |
| **YTS** | **added** | Real JSON API; the base moved to **`yts.gg`** (its own response says it is moving again to `movies-api.accel.li`, kept as fallback). Movies only, but `quality`, `size_bytes`, `seeds`/`peers` and `hash` are exact. |
| **EZTV** | **added, with a filter** | `eztvx.to/api/get-torrents` — TV only, IMDb-keyed. |
| **The Pirate Bay** | **added** | `apibay.org/q.php` JSON: `name`, `info_hash`, `seeders`, `size`, `category`. Widest net, covers both. |
| 1337x | **not added** | Answers Cloudflare's challenge: **403 + 5.6 KB "Just a moment…"** to any non-browser client. Same class of wall as VixSrc's playlist; scraping it from a phone is not fixable in app code. |
| RARBG / Zooqle / SkyTorrents / TorrentProject | **dead** | RARBG shut down in 2023; the others are gone or moved beyond recognition. |
| LimeTorrents | not added | `limetorrents.lol` 301s to `.fun` (HTML only) — another fragile scrape for a marginal source. |
| Nyaa | not added | RSS works, but a movie query returns manga/music/literature. Anime is out of this app's scope. |

**EZTV's API is broken in a way that matters.** `?imdb_id=tt0903747` (Breaking Bad) returns the
latest torrents *across all shows* — the first capture was Boston Blue and Fire Country. The rows do
carry their own numeric `imdb_id`, so `parseEztvGetTorrents` filters on that and drops anything it
cannot identify. Without it a Breaking Bad search offered a 2026 episode of *Newlyweds* labelled a
match. The cost is honest: EZTV only contributes for shows in its recent feed, and the log says so —
`eztv: 0 release(s) for tt0903747 S1E1 (100 recent row(s) screened)`.

Also worth knowing: **EZTV returns numbers as strings** (`"size_bytes": "1200352510"`,
`"season": "2"`) while `seeds` is a real int, in the same object — `asNum()` exists because of that.

### Device evidence (debug build, logcat)

```
movie 157336 (Interstellar):
  torrentio: 142 · tpb: 95 · yts: 5 · knaben: 54
  torrent search: 215 release(s) from Torrentio+TPB+YTS+Knaben

tv 1396 S1E1 (Breaking Bad):
  tpb: 31 · torrentio: 74 · eztv: 0 (100 recent row(s) screened) · knaben: 32
  torrent search: 101 release(s) from TPB+Torrentio+Knaben
```

The picker header names the sources that answered (`TPB + Torrentio + YTS + Knaben`), each row shows
its provider, and `test/torrent_sources_test.dart` pins all three parsers to the captured payloads in
`test/fixtures/` (14 cases). Tests: **336 passing, 2 failing** (the same external PlayTorrio ones).
