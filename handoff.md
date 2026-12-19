# Handoff — TMovies Flutter / RB Live P2P (updated 2026-11-16)

Project: `C:\Users\user\Downloads\mobiesforapp\tmovies_flutter` (no git repo — back up before big edits).
Package: `com.tmovies.flutter`. Scope: movies + TV, plus sports (live TV/PPV/RB Live).
Companion docs: `handoffp2p.md` (P2P deep-dive), `docs/RBLIVE_P2P_PLAN.md`, `docs/RBLIVE_SPORTS_PLAN.md` §11–§13.

**Read §0.0 first (three open defects), then §0 for the playback/download state. §1 and §4 below are historical P2P notes.**

---

## 0.0 OPEN ISSUES — ALL UNRESOLVED (2026-11-16)

Three defects the user reported on the OnePlus while watching **Oblivion (2013)** and
**Project Hail Mary**. Each has a fix in the installed APK (63,778,850 B, 21:06) but **none is
device-verified**, so all three stay open until the acceptance check below passes on the phone.
Do not mark any of them fixed on the strength of the build alone — the user has been burned by
"fixed" builds before.

---

### 0.0.1 Wrong-content streams ("troll video", 1:26 clip, 2-min film) — **UNRESOLVED**

**Symptom (user, three separate runs).**
- Oblivion plays a **1:57 music video** (a man singing into a microphone) instead of the film.
- Project Hail Mary plays the right film (1:45:37), then at some point shows a **2:00** stream.
- Happens **sometimes with no interaction at all**, sometimes right after tapping a subtitle.
- Earlier framing of the same bug: "right movie but wrong stream (1:26 of the movie)".

**Root cause found.** Two separate mechanisms, both real:
1. Right after a subtitle was chosen, mpv logged an error (bad/odd subtitle file). The player
   treated **any** mpv error line as "this candidate died" and advanced to the next candidate.
   The next candidate was a source serving an advert/clip, so the video changed by itself.
2. Nothing in the pipeline ever compared the *content* with the title. A provider returning a
   2-minute ad for a 2-hour film was played, logged, and kept.

**Changes in the tree** (`lib/features/player/direct_player_screen.dart`,
`lib/core/media/player_surface.dart`).
- `PlayerSurface._onMpvError` + `isNonFatalMpvError`: subtitle/ASS/font/audio-device error lines
  are logged, never promoted to a fatal error; an error that arrives while the picture is playing
  is also not fatal.
- `_checkErrorStall` (12 s grace): an ignored error that then leaves the playhead stuck *is*
  escalated to a real failure, so genuine mid-play deaths still recover.
- `_checkDurationMismatch`: TMDB runtime (already fetched for the title) vs the duration the
  player reports. Films only (`itemType == 'movie'`, expected >= 40 min). Under 50 % of the real
  runtime rejects the URL, removes it from `_scrapedPool`/`_scrapedByProvider`, shows
  `Wrong stream (N min, film is M min) — trying another source`, and advances to the next
  candidate.
- `_providerStrikes` (static, session-wide) + `_demoteBadProviders`: a provider that served wrong
  content is sorted to the back of every later candidate list in this app run.
- `_rejectedUrls`: a rejected stream is never offered again, including from the server sheet.
- `_confirmSubtitleLoaded`: a subtitle that never becomes a track now shows
  `Could not load the <language> subtitle` instead of failing silently.
- Test: `test/mpv_error_policy_test.dart` pins both sides of the fatal/cosmetic split.

**Why still unresolved.**
- Never exercised on a device: no run has hit a wrong-content stream since the build.
- The duration rule is a heuristic. Open questions: (a) does a candidate that opens as an ad and
  then switches to the feature get rejected wrongly (mpv reports the ad's duration first)?
  (b) does TMDB `runtime` exist for every film played (null means the check is skipped)?
  (c) TV is deliberately excluded — an episode's length is never judged.

**Acceptance check.**
1. Play Oblivion; if a provider serves the clip, expect the snackbar and an automatic move to a
   correct source within a few seconds, with no manual source change.
2. Play Project Hail Mary across a chapter boundary; the duration must stay ~1:45:37 and nothing
   may swap on its own.
3. Choose a subtitle mid-film on both a working and a broken subtitle file; the film must keep
   playing, and the broken one must produce the `Could not load …` snackbar.
4. Play a TV episode; confirm no false `Wrong stream` rejection (TV is excluded by design).

**If it fails:** log lines to grep (debug build + `LOG_TO_FILE`):
`direct player: wrong stream —`, `ignoring error on a playing stream:`,
`error + stalled playhead`, `fallback to candidate #N`.

---

### 0.0.2 HDR looks unmapped again — **FIXED + DEVICE-VERIFIED 2026-11-16 (see §0.0.4)**

**Symptom.** 4K HDR films play with SDR/unmapped colour again ("looks like unmapped hdr now"),
after an earlier build had shown correct HDR.

**Root cause found.** The HDR surface was **compile-time only**:
`Media3Surface._hdrSurface = bool.fromEnvironment('MEDIA3_HDR_SURFACE')`, default **false**.
Every release built without that flag sent HDR through the **texture** path, which samples
PQ/BT.2020 into an sRGB GL texture and throws the metadata away — the exact bug §0.6 fixed for
one hand-built APK. The fix never became a default, so it was lost on the next build.

**Changes in the tree.**
- `Media3Surface({bool? hdrSurface})` — the surface is chosen at runtime; the env flag is only
  the fallback default (`defaultHdrSurface`).
- `_chooseLocalEngine` / `_swapSurface` in the player screen: before the first frame the local
  container is probed with `HdrProbe.probeTransfer`. HDR (`pq`/`hlg`) swaps to
  `Media3Surface(hdrSurface: true)` (real `SurfaceView`, PQ intact); SDR/unknown stays on libmpv.
  The probe future is awaited by `_loadAndAutoPlay` via `_engineReady`, so no frame renders on the
  wrong surface.
- New setting **Settings → Playback → Downloaded video player**: `auto` (default: HDR in Media3,
  everything else in mpv), `media3`, `mpv`. Persisted as `local_video_engine`.

**Why still unresolved.**
- The trade-off is structural and is now the user's choice: the HDR `SurfaceView` composites
  **above** the Flutter canvas, so the Flutter OSD (back/title/lock/brightness/±10 s/seek/speed/
  Audio & Subtitles) cannot be drawn over it — the native `PlayerView` controller is the chrome on
  the HDR path. Choosing `mpv` instead restores the OSD but HDR colour then depends on libmpv
  tone-mapping, which has looked dark before.
- Not measured on the OnePlus since the change. §0.6's objective checks are the only proof.

**Acceptance check (objective, never a screenshot — screencap tone-maps HDR).**
- `adb shell dumpsys display | grep hdrSdrRatio` → greater than 1 while the film plays.
- `adb shell dumpsys SurfaceFlinger | tr ' ' '\n' | grep -E 'BT2020|hdr10'` →
  `dataspace=BT2020_ITU_PQ`, `hdr10=true`.
- Visual comparison against VLC/JustPlayer on the same file.

**Then decide the standing question:** is losing the Flutter OSD on HDR acceptable, or is the
VyseTV-style overlay required (SurfaceView added to `android.R.id.content`, FlutterView raised
above it and made translucent)? The §0.6 attempt failed because Flutter painted the route
*underneath* the translucent player, so that path needs its own player Activity or a custom
plugin, not a PlatformView.

**If it fails:** if `hdrSdrRatio` is still 1.0 with `auto`, the swap did not happen — check the
`local engine:` log lines (probe result and chosen engine).

---

### 0.0.3 `movie_85.mp4` (Raiders, 1080p SDR HEVC) drops to ~9 fps — **FIXED + DEVICE-VERIFIED 2026-11-16 (see §0.0.4)**

**Symptom.** Constant, repeatable ~9 fps on a 1080p SDR file that is lighter than the 4K HDR film
which plays fine. Not occasional stutter — every play.

**Root cause found.** Local files were **all** routed to Media3:
`_surface = (local != null && !kLocalMpv) ? Media3Surface() : PlayerSurface()`, and `kLocalMpv`
is an opt-in build flag that is false in every release. Media3's HEVC copy-back path is the same
~9 fps trap documented earlier; libmpv's software HEVC decode held 23.976 with zero drops on the
same file.

**Changes in the tree.** The same engine chooser as §0.0.2: SDR/unknown local files now play on
libmpv (software decode, full Flutter OSD), HDR files on Media3's `SurfaceView`. The
`Downloaded video player` setting overrides per user.

**Why still unresolved.**
- Not measured since the change. "Lighter than the 4K" is a codec/bitrate assumption — the file is
  10-bit SDR HEVC, and software decode of 1080p 10-bit on this SoC is plausible but unproven at
  23.976 in the current configuration.
- `localDecodeMode` still exists and can force hardware (`mediacodec`, `mediacodec-copy`) for HDR
  files; an SDR file in a hardware mode is forced back to software by `_applyPerformanceTuning`,
  but that interaction has not been re-tested since the engine split.

**Acceptance check.**
- Debug build: `adb logcat | grep -E 'native decode|mpv'`; release: `player_diag.txt`. Expect
  `native decode: mode=no hwdec=no ... local=true` and 23.976 with zero dropped frames.
- Visual: motion matches the 4K HDR film, no repeated skipped frames.
- The Flutter OSD must be present — that proves the libmpv path was chosen, not Media3.

**If it fails:** still ~9 fps means the surface is still Media3 — check the `local engine:` line.
If it is libmpv and still slow, next steps are `LOCAL_SW_DECODE`/thread settings and
`vd-lavc-skiploopfilter`.

---

### 0.0.4 RESOLUTION — both playback defects fixed and measured (2026-11-16 late)

Three separate faults sat behind §0.0.2/§0.0.3; all three are now fixed in the tree and
verified on the OnePlus (`3B15CQ0147B00000`, Android 17) with a debug build
(`START_ROUTE=/downloads`, `LOG_TO_FILE=true`).

**Fault A — the swap could never run.** `_surface` was `late final PlaybackSurface`, so
`_swapSurface` threw `LateInitializationError: Field '_surface' has already been
initialized` on its first assignment. Every HDR verdict that reached the swap left the
player dead; this is why no build ever showed mapped HDR. It is `late` now — never make
it `final` again.

**Fault B — SDR never left Media3.** `_chooseLocalEngine`'s non-HDR branch logged
`libmpv for SDR/unknown` and `return`ed without swapping, so the surface stayed the
Media3 TextureView built in `initState`. That is the §0.0.3 ~9 fps trap. It now swaps:
`if (_surface is! PlayerSurface) await _swapSurface(PlayerSurface())`.

**Fault C — nothing could tell an HDR MKV from SDR.** `HdrProbe` reads container metadata
only, and the common MKV remux has none: Interstellar's `Tracks → Video` master is 22
bytes (PixelWidth/Height + DisplayWidth/Height, **no `Colour` element**). `ffprobe` on the
file reports `bt2020nc / smpte2084 / bt2020 / yuv420p10le`, i.e. the colour lives in the
HEVC SPS VUI. Two detectors were tried:

| Probe | Result on `movie_157336.mkv` | Verdict |
|---|---|---|
| MediaCodec output format (`MediaExtractor` + `MediaCodec`, texture surface) | `standard=1 transfer=3 range=2` → “SDR”, after ~4 s | **Removed.** A false negative for PQ; no way to distinguish defaults from a real SDR verdict. |
| libmpv `video-params.gamma` | `gamma=pq`, `sig-peak 49.26`, `bt.2020-ncl`, 23.976 fps, 0 drops | **Kept.** Only reader that sees the bitstream VUI. |

**Final engine flow** (`direct_player_screen.dart` + `player_surface.dart`):

1. Container probe (`HdrProbe`) answers when it can — MP4 `colr` files still start on Media3.
2. Otherwise the file starts on **libmpv** (SDR-safe, OSD intact, software decode).
3. ~0.9 s after open, `PlayerSurface` reads `video-params.gamma` (one shot per open) and
   reports `'pq' | 'hlg' | 'sdr'` through `onFrameTransfer`; the same read drives the SDR
   backstop (`bt.1886` on a hardware mode → reopen in software) — now at ~1 s instead of 4 s.
4. On `pq`/`hlg`, with `local_video_engine == auto`, the screen swaps to
   `Media3Surface(hdrSurface: true)` and reopens at the current position
   (`_upgradeToHdrSurface`). `_hdrUpgradeTried` prevents a loop and resets when the URL
   changes.

**Device evidence (2026-11-16 22:59):**

```
frames watch: gamma=pq hwdec=mediacodec-copy
local engine: frames are pq — switching to the Media3 SurfaceView at 591800ms
hdrSdrRatio 4.926001                        (was 1.0 on the texture path)
SurfaceFlinger: dataspace=BT2020_ITU_PQ, hdr metadata types=3
progress persisted 600390ms/10144218ms      (playback continued across the swap)
```

```
Raiders on libmpv: mode=no hwdec=no, gamma=bt.1886
SurfaceFlinger frame counter: 494 frames / 20 s = 24.70 fps    (was 17-18 fps on Media3)
```

**Cost / open trade-off:** an HDR MKV now shows ~1 s of mpv's tone-mapped picture before
the switch to true HDR10. The alternative (a bitstream SPS/VUI parser in `HdrProbe`) would
remove that second but is a real HEVC+H.264 parser to write and test; the frame probe is
what ships today.

**Settings note:** `local_video_engine = media3` still means “Media3 with the texture”. A
file whose colour the container reports will still be shown as unmapped SDR under that
setting; `auto` (default) is the path that upgrades. Revisit if that setting is meant to
imply HDR-capable Media3.

**Working method frozen:** `docs/PLAYER_ENGINE_REFERENCE.md` (invariants + verbatim code) and
`docs/snapshots/2026-11-16_player_engine/` (byte copies + `SHA256SUMS.txt` + `RESTORE.md`).
If playback breaks again, restore from there before debugging.

**Device/tool notes corrected:** logcat **works** on this OnePlus (`TMoviesMedia3`,
`TMoviesHdr` tags visible; Dart `print` still only reaches `app_flutter/tmovies.log`), and
the phone now enumerates as plain USB serial `3B15CQ0147B00000` — the TLS URI in §8 is not
needed. The phone currently runs the **debug** build with `START_ROUTE=/downloads`.

---

### 0.7 Stream sources — live audit and four fixes (2026-11-17)

The "wrong-content streams" symptom has a second, upstream cause: **the primary source
(Movy, 17 shards) was dead for every title**, so playback fell through to the weaker
providers — the ones that serve ads and troll clips. A live canary of all 35 registered
scrapers for Oblivion (`tmdb 75612`) found 14 empty; four of them were our bugs:

| Source | Before | Cause (verified live) | Fix |
|---|---|---|---|
| **Movy** | 0 streams, every title | Both `db/api.wecollege.net` sit behind Cloudflare and answer a **403 HTML block page** to the app's request: mobile UA, no `Referer`/`Origin`. With `Referer/Origin: https://www.movy.sx/` + a desktop UA the seed and shard endpoints answer `200`. | `_requestHeaders` on the scraper's Dio |
| **RiveStream** | 0 streams | The pad table had **69 entries instead of 70** (`tmdb % 70` picks the pad), plus a typo at index 15 — so the gateway answered `Invalid secret key` and the scraper swallowed it. | Full 70-entry table; `test/rive_key_test.dart` pins `riveSecretKey('75612') == 'LTYyNTlkNzEy'`, the value the gateway accepts |
| **PurStream** | 0 streams | API host was `purstream.ad` (301, no JSON). The API lives on `api.purstream.ad`. | host fixed |
| **MeowTV** | 0 streams | The stream ticket is **single-use** (`410 Ticket already used`); the scraper fetched one ticket and fired six servers in parallel, so five always failed. | one ticket per server |

**After the fixes, same title:** Movy **20**, RiveStream **9**, MeowTV **3**, PurStream **1**
(previously all 0). Total answering sources for Oblivion: 21 → 23.

**Still empty, and why (not our code):**

- `cinebros` — API answers `200` and then never sends a body (still nothing after 30 s).
- `vidlux` — upstream returns `{"error":"vidsrc.buzz timed out"}`.
- `threeyedraven` — their host answers `502`.
- `vidqueen` — `{"meta":null,"source":null}` for this title.
- `yastream` — `{"streams":[]}` for this title.
- `vidvault` — page 200 but the `.quality-item` blocks are gone (site changed) — needs a re-port.
- `vidcore` — player page loads and carries `\"en\":\"…`; the enc-dec chain (`enc-vidcore` exists) fails later — needs a step-by-step replay.
- `watchout`, `vidspark` — shows-only by design; empty for a film is correct.

**The canary is in the tree:** `test/live_scrapers_probe_test.dart`.

```bash
flutter test test/live_scrapers_probe_test.dart --dart-define=LIVE_SCRAPER_TESTS=true
```

It prints one line per source — `id · OK/EMPTY/FAIL · n · ms · host` — for Oblivion. Run it
after any scraper change; it catches a dead endpoint in seconds without a device.

### 0.8 Wiring the fixed sources into what actually plays (2026-11-17)

Fixing the scrapers was not enough: whichever source the player trusts decides what plays.
Three gaps were closed in `direct_player_screen.dart` / `stream_scraper.dart`:

1. **A pinned stream was the whole list.** When a gate (`NativeSourceGate` → VidZee/Hexa) or a
   torrent hands the player one resolved URL, `_candidates` used to be that one row, so the
   registry's sources were never fetched and a wrong/stalled stream had nothing behind it but
   the embed. `_addRegistryFallbacks` now runs the registry in the background *while the resume
   prompt is still up* and appends its candidates behind the playing one (nothing switches on
   its own). Device log (Oblivion, Realme):

   ```
   direct player: pre-resolved source  (HLS · dcloud · VidZee)
   scraper movy: 7 stream(s)
   direct player: scrapers added 42 candidate(s)
   direct player: 42 registry fallback(s) behind the pinned source
   ```

2. **Registry candidates were last.** `final all = [...directCandidates, ...variantCandidates,
   ...extras]` put PlayTorrio's own rows ahead of every scraped source. Now
   `[...extras, ...directCandidates, ...variantCandidates]` — the registry (Movy first) leads.

3. **Scraped headers were dropped by `ScraperRegistry.rank`.** It built `RankedCandidate`s from
   `ResolverStream` (no headers field), so a scraped stream that needs the provider's own
   `Referer`/`Origin` (VidZee's CDN, Rive's mirrors, Movy's shards) answered 403 in the player —
   another way a source looked broken. `rank()` now keeps a url→headers map and re-attaches them.

**Movy speed.** With all 17 shards in parallel it took 12-20 s, past the registry's 12 s cap, so
it contributed nothing even after the header fix. It now asks the shards in **waves of six** and
stops at the first wave that answers: `scraper movy: 7 stream(s)` in ~4 s on Oblivion (16 when
the first wave is empty and the rest runs). The full wave list only runs for dub-only/obscure
titles.

**Known cost:** the Auto path still awaits the registry before the first frame (the slowest
scraper bounds it, ~10-12 s). The pinned path starts immediately and merges in the background —
that is the better shape if the Auto path should start fast too; it needs the same treatment
(PlayTorrio first, registry attached behind it).

### 0.9 Auto never embeds while a direct source is still untried (2026-11-17)

Rule (user): **in Auto, the embed is the last resort — only when every source is dead.**

`_advanceCandidateOrEmbed` used to jump straight to the embed as soon as the in-memory
candidate list ran out. It is now async and, before that, runs one **deep sweep**
(`_deepResolveFresh`):

- every registered scraper with a **30 s** budget and up to **8 rows per source** (the normal
  pass keeps 12 s / 3 rows), plus the resolver again;
- everything already tried (`_rejectedUrls` + current candidates) is excluded, so a rejected URL
  can never come back;
- any new candidate is appended and played at the same playhead; only an empty sweep reaches
  `_fallbackToEmbed`.

Other premature exits are gone too:

- a **resume stall** now advances to the next source instead of handing over to the embed;
- a **first pass that finds nothing** sweeps with the long budget before opening the embed.

Logs to grep: `direct player: listed sources exhausted (…) — sweeping the registry before the
embed`, `registry sweep added N source(s) — trying candidate #i`, `registry sweep found nothing
new — every direct source is dead`, `first pass found nothing — sweeping the registry`.

**Also fixed while measuring:** `_resolve` scraped the registry a second time even though
`_loadAndAutoPlay` had just done it, so Auto paid every scraper twice (~38 s to first frame on
Oblivion). `_registryCache` now carries the first pass into `_resolve` — **~22 s** measured after
the change (0.9's deep sweep is not on that path).

**Known cost:** Auto still waits for the slowest scraper before the first frame (~20 s worst
case here). The pinned path (gate/torrent) starts instantly and merges in the background; Auto
could do the same — start on the first source that answers, attach the rest behind it — but that
is a separate change and was not made.

### 0.10 "Ask + Resume" never played a download — the container probe (2026-11-17)

**Symptom (user).** Resume behaviour *Ask*: pick a downloaded film, the prompt appears, tap
**Resume** — nothing plays, "Loading video…" forever. With *Always* the same file resumes fine.

**Root cause — two probes of the same 4 GB file, and the second one blocking the open.**
`HdrProbe.probeTransfer` walks the container (MP4 boxes, then EBML) to read the transfer
characteristic. It ran twice per local play: once in `_chooseLocalEngine`, once again inside
`PlayerSurface.open`. The second walk, issued while a resume open was pending, blocked —
measured at **> 12 s and no end in sight** on `movie_157336.mkv` (4.2 GB, 1080p HDR10 MKV). The
*Always* path never showed it because the prompt never sits between the two probes.

Instrumented evidence (debug, Ask, tap Resume):

```
19:44:08.555  direct player: play #0 → …/movie_157336.mkv (startAt=6336146)
19:44:08.566  native open: isLocal=true url=…/movie_157336.mkv
              … nothing for 20 s — the open was inside HdrProbe …
```

**Second defect in the same window:** `PlayerSurface()`'s constructor fired
`unawaited(_applyPerformanceTuning())` with no arguments — i.e. the **stream** defaults
(`mode=auto-safe hwdec=auto-safe … local=false`) on every surface, including local ones, racing
the real tuning that `open` applies. It showed up in the log as a phantom
`native decode: … local=false` with no `native player open` after it.

**Fixes.**
- `HdrProbe` memoises by path (`_cache`) and logs `native open: probe Nms`; the second call is
  **3 ms**. Downloads never change, so a path key is safe.
- The constructor no longer tunes; `open` is the only place that sets decode properties.
- Kept the cheap instrumentation: `native open: probe Nms` / `native open: stop Nms`.

**Verified (Realme, Ask, tap Resume):**

```
19:46:19.933  native open: isLocal=true …
19:46:19.938  native open: probe 3ms
19:46:20.099  native open: stop 159ms
19:46:20.136  native player open: … startAt=6398136ms
19:46:21.368  native player resume ok from mpv start (6398136ms of 6398136ms)
19:46:21.391  local engine: frames are pq — switching to the Media3 SurfaceView
19:46:31.773  direct player: progress persisted 6398167ms/10144256ms
```
Screenshot at 1:01:47 with the OSD up confirms picture. **Tap → playing: ~1.2 s.**

### 0.11 Ask + Resume: a tap in the first seconds had nothing to resume (2026-11-17)

**Symptom (user).** Tapping **Resume** within ~5 s of the prompt appearing does nothing; wait ~10 s
and the same tap works.

**Two races, both in the gap between the prompt and the first frame.**

1. **The tap could beat the candidate list.** `_bootstrap` sets `_showResumePrompt` and *then*
   calls `_loadAndAutoPlay`, which for a download first probes the container (~2-4 s) and only
   then creates the offline candidate. `_resumeNow` found `_candidates` empty, parked the choice in
   `_resumePending` ("waiting for the resolver") and returned — but the **local branch never
   looked at `_resumePending`**, so nothing ever played. The 1a/pre-resolved branch already
   honoured it; the local one did not.
2. **The tap could open on a surface that was about to be swapped.** `_chooseLocalEngine` is
   awaited *inside* `_loadAndAutoPlay`; a tap that landed before it finished started `_play` on the
   current surface, then `_swapSurface` disposed that surface mid-open.

**Fixes.** `_play` now awaits `_awaitEngineReady()` first (every entry point: tap, fallback, HDR
swap). The local branch runs `_runPendingPlaybackChoice()` when `_resumePending`/`_startOverPending`
is set, so an early tap is honoured as soon as the file is ready.

**And the probe itself got fast.** The container walk read 1-9 bytes per `setPosition`/`read` pair;
over FUSE that cost **24 s** on `movie_157336.mkv` (4.2 GB), then 4 s after a budget cap, and it
was still the thing the tap was waiting for. Now:
- one 256 KB window per read (`_Buf`), so the walk is a handful of buffered page reads;
- the container is chosen by magic (`1A45DFA3` = EBML) instead of trying MP4 boxes first;
- the Segment walk stops at the first `Cluster` (muxers always write `Tracks` before it);
- results cached by path.

**Measured (Realme, Ask):** `local engine: probe 2303ms` (first) → `native open: probe 14ms`
(second), resume ok **0.7 s after the tap**, picture confirmed by screenshot at 7142 s. Taps at 1 s,
3 s and 30 s all play.

### 0.12 The second (grey) spinner on the HDR swap (2026-11-17)

**Symptom (user).** During the HDR hand-off two spinners appear: the app's red `Buffering…` ring, and
a **grey** one for under a second.

**Cause.** The grey one is Media3's own `PlayerView` buffering indicator, enabled in the HDR layout:
`android/app/src/main/res/layout/media3_player_view_surface.xml` had
`app:show_buffering="when_playing"`. It draws while the SurfaceView's ExoPlayer is re-opening at the
resume position. The texture layout already said `never`.

**Fix.** `app:show_buffering="never"` on the SurfaceView layout. Purely presentational — it does not
touch decoding, the surface type or HDR; the swap still happens (`frames are pq — switching to the
Media3 SurfaceView`), picture resumes at the same position.

Verified on the Realme: a 12-frame screenshot burst across the swap shows only the red ring, then the
film (`Auto 7532s/10144s`), and `progress persisted` keeps advancing every 2 s.

### 0.13 Sources: the registry is now the fallback for every path (2026-11-17)

**Why one source produced the embed.** `PlayerScreen.route` turns the saved
`preferred_source` into a `NativeSourceGate` with **one** scraper (`VidZee` by default) and that
source's WebView as its only fallback. Nothing on that path built the registry, so the other 35
sources were never asked — The Matrix died on VidZee's own URL (`ffurl_read 0xffffff92`) and the
WebView opened 6 s later, while 29 registry candidates arrived 7 s after that, behind it.

**Fixes.**
- `NativeSourceGate` with nothing extractable now hands over to `DirectPlayerScreen` (registry,
  embed only after the sweep) instead of opening the embed. The gate's own source is passed as
  `embedFallbackSource`, so the last resort is still the one the user picked.
- A dying pinned stream waits for the registry pass that is already running
  (`_fallbacksTask`) before the sweep and before the embed.
- The 30 s deep sweep now runs for **every** source, not just Auto.
- Candidates are tracked by URL (`_triedUrls`), so a merged/re-sorted list cannot replay the dead
  URL or skip a live one.

**Three sources from the VyseTV report were missing and are ported** (`lib/data/scrapers/`):

| id | file | result for The Matrix (live probe) |
|---|---|---|
| `torrentio` | `torrentio_scraper.dart` | **OK, 2-4 streams, 1.3-1.7 s** — the addon's SSE feed; a buffered GET waits for a close that never comes, so it is read as a stream and cancelled at the first batch |
| `mapple` | `mapple_scraper.dart` | **OK, 9 streams, ~12 s** — six servers behind a cookie session + PoW; the PoW must run inline (`Isolate.run` inside the scraper sandbox failed silently and cost the whole source) |
| `cinesrc` | `cinesrc_scraper.dart` | **EMPTY from this network** — `POST /api/c/bootstrap` answers `428 Precondition Required` (DDoS-Guard) even with the page's cookies. Ported faithfully (two-stage PoW, enc-dec.app), so it will work where the guard doesn't fire |

Registry is now **38 sources**; `kCanonicalScraperOrder` appends the new ids to any stored order.

**Slow sources only miss the foreground pass.** The device log shows both `scraper movy: timed out
after 12s` and `scraper mapple: timed out after 12s` (they answer at 8-12 s / ~12 s), then both land
via the deep sweep. The registry pass behind a playing pinned stream waits on nobody, so
`_addRegistryFallbacks` now calls `_scrapedCandidates(..., timeout: 25 s)`: Movy and Mapple reach the
fallback list there instead of being cut. The 12 s cap stays for the foreground/Auto pass, where the
user is waiting.

**English first.** Ranking had no language notion, so `The_Matrix_Hindi` outscored English
releases. `ScraperRegistry.rank` now demotes rows whose label or path carries a dub tag
(hindi/tamil/telugu/…/dubbed/italian/…), stable within each group, and never drops them.
`test/source_language_rank_test.dart` pins it.

**Verified on the Realme** (`START_ROUTE=/player/603/movie`, source setting still VidZee):
```
21:29:38  resume tapped at 203223ms
21:29:38  native player open: cdn2.slowcloud.live/…/bigtits.m3u8      ← VidZee, the troll URL
21:29:44  error on candidate #0 → fallback #1 → #2
21:29:44  native player open: bcdn.hakunaymatata.com/…h265…mp4       ← English
          screenshot: The Matrix at 207s/8176s, English subtitles, no WebView
```

### 0.14 Loading screen names the source and its progress (2026-11-17)

The spinner said "Buffering…" and nothing else, so a fallback looked identical to a hang. Under it
there is now one grey line:

```
Buffering…
VidZee · 1 of 1 · searching 19/38
```

- **Provider** — the `[Provider]` suffix every scraped row carries (`Movy`, `VidLink`…); for a
  gate-pinned stream, the gate's own source label (`VidZee`), which is why the gate now passes
  `embedFallbackSource` on the *success* path too.
- **Position** — `1 of 32` is where the candidate being opened sits in the current list.
- **Sweep progress** — `searching 19/38` appears while the registry is still answering: the
  registry takes an optional `onSource(id, found)` callback and the screen counts it. Without this
  a pinned stream showed "1 of 1", which read as "only one source exists".
- **Search phase** — with no list yet: `Searching sources · 12 of 38`.

Two wording fixes came with it: a gate-pinned HLS URL arrived as `torrentUrl` (it is just a
pre-resolved URL), so the overlay said **"Connecting to torrent swarm…"** for VidZee; the swarm
text now keys on `torrentHash`.

Verified on the Realme (`/player/603/movie`, source setting VidZee): screenshot mid-open reads
`Loading video… / VidZee · 1 of 1 · searching 19/38`.

### 0.15 English subtitles never loaded: OpenSubtitles serves `.gz` (2026-11-17)

**Symptom (user).** On online titles, picking an **English** subtitle always failed ("Could not load
the English subtitle"), while other languages loaded fine.

**Cause.** The English entry's URL is a **gzip archive**:

```
sub-add https://dl.opensubtitles.org/en/download/src-api/vrf-…/filead/1951976249.gz, select, English, en
mpv error cplayer: Can not open external file …1951976249.gz
```

libmpv will not open a remote `.gz`; the other languages came back as plain `.srt` URLs, which is why
only English failed. Nothing in the app looked at the extension. (A second, unrelated defect found on
the way: downloaded/local subtitles were applied *before* `open`, so mpv's `sub-add` had no media to
attach to and failed silently — the auto-selected side-load never appeared on a download either.)

**Fix.**
- `lib/core/media/subtitle_file_cache.dart` — `localSubtitlePath(url)` downloads a `.gz` subtitle,
  inflates it, strips a UTF-8 BOM and writes a cached `.srt` under `<cache>/subs/<hash>.srt`.
  `.zip` is not supported (no archive dependency) and is left to fail loudly.
- `_applyExternalSubtitle(item)` is now the single path for every selection (dialog, TV sheet,
  auto-apply), so the inflation happens once, in one place.
- The auto-apply moved to **after** `open`, and `_confirmSubtitleLoaded` counts a successful apply as
  loaded (mpv reports no track for some side-loaded files).

**Verified on the Realme (The Matrix, online, VidLink stream):** picking English logs
`subtitle cache: 92280B → /data/user/0/com.tmovies.flutter/cache/subs/143edfc4.srt`, no `sub-add`
error, and the Audio & Subtitles dialog shows the English row checked. The dialog also lists the
container's own `In video · English` track separately, which is where the "four English rows" came
from (one embedded, three downloads).

### 0.31 App typeface is now SF Pro Display — 2026-11-23

The theme's global family was `SFProText` (one reference, `lib/app/theme.dart`); titles already opted
into `SFProDisplay` by hand in ~10 widgets. Everything is Display now: the theme sets
`fontFamily: 'SFProDisplay'`, so the manual overrides are redundant but harmless.

`SFProText` was dropped from `pubspec.yaml` as well — nothing referenced it, and not shipping the six
Text subsets saves ~0.3 MB.

Verified the bundled `assets/fonts/sfpro/SFProDisplay-*.otf` really are the Display faces by reading
the OTF `name` table (`family = SF Pro Display`, e.g. `SF Pro Display Semibold`). They are the trimmed
Latin subsets (72-85 KB each); the originals in the user's download folder are 2.2 MB each, so swapping
them in would add ~13.6 MB for glyph coverage the UI does not use. Offered, not done.

### 0.39 The version in Settings now comes from the APK — 2026-11-25

`AppUpdateService.currentVersion` was a hard-coded `'1.1'`, so a 1.2.0 install still reported "Current
version: 1.1" while the RTDB feed (`latest_ng` = `1.2.0`, `dl_link` → the Dropbox APK) already said
1.2.0. Bumping `pubspec.yaml` alone does not touch that constant.

- `MainActivity` answers `appVersion` on `com.tmovies.flutter/native` with
  `packageManager.getPackageInfo(packageName, 0).versionName`.
- `AppUpdateService.loadInstalledVersion()` is called from `main()` and replaces the constant; the
  constant stays as `'1.2.0'` for tests and for the first frames.
- `test/app_version_channel_test.dart` pins the channel → `currentVersion` path (3 tests).

Rebuilt at `1.2.0+5` (versionCode 5): universal `7370049f38bb8b77b5d3fb69772f0d3eedc0b1ef`
(85,689,145 B), arm64 `fcda8781fa176247ba89d20cdd1dd8e386307db2` (64,078,094 B), installed on the
OnePlus at 16:09:53.

**Open:** the Dropbox file behind `dl_link` is still the earlier 1.2.0 build (sha `9f7858e5…`), so an
in-app update downloads a build without this fix until that file is replaced.

### 0.38 1.2.0 release build — 2026-11-25

`pubspec.yaml` → `1.2.0+4` (versionCode 4, versionName 1.2.0). Both APKs are signed with the debug key,
the same key as every earlier build, so `install -r` upgrades in place.

| file | bytes | sha1 |
|---|---|---|
| `C:\Users\user\Downloads\tmovies-tv\1.2.0\TMovies-1.2.0-universal.apk` | 85,698,221 | `9f7858e5e1e850555d9c9a5443a699c052a86e6e` |
| `C:\Users\user\Downloads\tmovies-tv\1.2.0\TMovies-1.2.0-arm64.apk` | 64,076,858 | `345edd22355baa81b50f10da3312371e4a2d45c7` |

Notes in `docs/release-1.2.0.md`. Verified on the OnePlus: `versionName=1.2.0`, `versionCode=4`,
launches to Choose Your Profile (6 profiles, admin, Downloads (4)).

Build commands (a `flutter clean` was run first, so the universal build is a full rebuild):

```
flutter build apk --release --dart-define=LOG_TO_FILE=true
flutter build apk --release --target-platform android-arm64 --dart-define=LOG_TO_FILE=true
```

`--target-platform android-arm64` still lists three ABIs in `aapt2 dump badging` (plugin prebuilts),
so the "arm64" file is a size optimisation, not a strict split.

### 0.37 The P2P *streams* stay — only the engine went — 2026-11-25

Correction to 0.36: the feeds the CDN refuses (`/hedy/`) must stay in the list and stay playable.
They are the P2P matches; RB's own web player joins the swarm, so the path changes but the match does
not disappear.

- `StreamSheet`: every feed with a URL is offered (`enabled = s.url.isNotEmpty`), a refused one is
  labelled `via web player` instead of being greyed out, and the header counts feeds rather than
  "answering" ones.
- `SportsScreen` / `TvSportsScreen`: `_feedIsPlayable` counts `/hedy/` and `/super/` feeds as
  playable, so the one-feed shortcut and the sheet both offer them.
- `SportsPlayerScreen` already routes `/hedy/` to `_openViaWebEmbed` (RB web player) and falls back to
  the CDN URL, so tapping one of these plays it.

What was removed is the native swarm engine and its mode/toggle — not the streams.

### 0.36 P2P RB Live mode removed — 2026-11-25

RB Live plays through RB's own web player (or the CDN URL) — the native swarm engine never worked from
this build, because the tracker announce is bound to RBTV+'s signing certificate. The whole P2P mode
is gone:

- `SportsPlayerScreen`: `useP2p` / `p2p` parameters, `_openViaP2p`, the peer-stats chip, the 30 s
  "no peers" watchdog and its snackbar. `/hedy/` feeds still go to the web player (new `_isRbFeed`
  check); if it cannot be resolved the CDN URL plays directly.
- `StreamSheet.allowP2p` and the per-row "via peers" / ads chips; a feed that needs auth is simply
  listed as unavailable.
- Settings: the phone's "P2P playback" and "P2P on Wi-Fi only" tiles, the TV settings P2P section,
  `p2pEnabled` / `p2pAcknowledged` / `p2pWifiOnly` in `PlaybackSettings`, their prefs and setters.
- Deleted `lib/data/p2p/` (engine + decision), `lib/dev/p2p_selftest.dart`, and their tests.

The TV settings Sources section was collateral damage of the cut and has been rebuilt (a switch per
scraper id bound to `sourceSettingsProvider`) — it had no equivalent on the phone screen either.

### 0.35 Why movy "never played" and why resolving is slow — 2026-11-23

Measured: `MovyScraper` alone takes **7.3 s** for The Matrix on the dev machine and returns 7 rows.
VyseTV's sub-10 s is the same order — the provider is not the difference.

1. **Every movy row is HEVC, and HEVC was excluded from the phone hardware allowlist** (`auto-safe`
   → `h264,mpeg4,mpeg2video`). So those rows decoded in software: the 4K ones never reached a frame,
   the 15 s watchdog killed them, and the list moved on — "movy always fails". HEVC is back in the
   allowlist; `auto-safe` still refuses a codec the device cannot do, and the SDR backstop demotes
   copy-back if it measures badly.
2. **movy answers ~6-7 s after the first rows**, and the player used to start and stay put. Late rows
   are appended (see 0.32) and now, within the first 20 s, a 4K row triggers an upgrade — verified:
   `direct player: upgrading to 2160p (CNO · Server 21)` then the open at 3840x2160.
3. **Round trips removed**: `ScrapeRequest` carries `title`/`year` from the player, so movy skips its
   metadata call entirely; the seed is cached per title for 10 min; the first scrape pass returns at
   3 s / 3 rows / 720p (the 4K upgrade covers quality).

**Still slow, and it is not the providers**: the device log shows the resume decision, then six
seconds of silence, then a burst of `connection timeout` against every host at the same instant —
~30 hosts being resolved at once is stalling on DNS. A warmup of the known hosts at app start is the
next lever.

### 0.34 CNO's 4K is labelled as dimensions — recognised now — 2026-11-23

CNO names its servers with raw dimensions and the numbers vary per release: `3840x2160`,
`3832x1604` (4K cropped to 2.39:1), `4096x2160` (DCI), `1920x800`. The parser only understood
`1080p`-style tokens, so those rows came back unknown: no badge in the sheet, and `1604` would have
ranked them below genuinely smaller rows.

- `qualityTierForDims(width, height)` in `release_info.dart` decides the tier from the **width**
  (≥3200 → 2160, ≥2400 → 1440, ≥1700 → 1080, ≥1100 → 720), because a 4K master cropped to 1604 lines
  is still 4K. `ReleaseParser` uses it when no `…p` token is present, and `splitQuality` uses the same
  helper for the sheet badge, so label and ranking cannot disagree.
- The `maxHeight` ceiling no longer **rejects** a taller row: it is kept, flagged `overCeiling`, sorts
  last, and `_autoCandidate` skips it while anything inside the ceiling exists. Otherwise recognising
  CNO as 4K would have made those rows vanish for anyone on a 1080p ceiling — the opposite of the ask.
- `test/cno_dimensions_test.dart` pins the five dimension shapes, the 1440p/1080p boundaries, and the
  over-ceiling behaviour.

### 0.33 A dead relay held the screen for two minutes — 2026-11-23

Report: "stuck at torrentio for ~2m, then resolves on a VidZee hindi stream".

- torrentio's relay (`s.torrentio.to/server/stream?session=…`) is fine in general — 206, `ftypisom`,
  0.45 s to first byte for The Matrix — but when a relay is dead it accepts the connection and sends
  nothing. mpv's default network timeout is effectively forever, and the only stall detector we had
  (`_checkErrorStall`) waits for an *error* first. Nothing produced one.
- **First-frame watchdog for every engine**, not just ExoPlayer: 15 s for libmpv, 8 s for Media3, and
  the provider is struck (`_providerStrikes`) so the next title does not start on it.
- **`network-timeout=10`** for network playback in `PlayerSurface`, so any HTTP stall fails within ten
  seconds instead of sitting on a black frame.

Both changes only shorten the path to the fallback; they do not change which source is chosen when
one plays.

### 0.32 Early exit was hiding movy (4K) — fixed with a late merge — 2026-11-23

User pushback: "are you sure The Matrix only has a handful of sources, not including movy?" — they were
right, and the regression was mine.

`MovyScraper` for tmdb 603 returns **7 streams** (Miami/Boise 4K + 1080p, Nashville/Chicago/Reno
auto) in ~13 s. The early-exit in `scrapeAll` (4 s grace, 4 rows, one 1080p) returns long before that,
and the slow providers' rows were discarded — so movy never reached the candidate list while VyseTV,
which waits, plays it.

`scrapeAll` now takes `onLate`: once the *slowest* provider finishes after an early return, the full
merged list is delivered. `_scrapedCandidates` ranks it, appends anything not already known to
`_candidates` and to `_scrapedPool`, and logs `N late source(s) appended`. First frame stays fast; the
4K rows arrive a few seconds later and are selectable (and fallbacks) immediately.

The earlier benchmark line "movy 2/6, matrix EMPTY" was an artefact of running 38 scrapers at once in
one process, not of the provider.

### 0.30 Speeding up "Finding streams" — 2026-11-22

Measured on the Realme (The Matrix, from search → Resume): tap to first frame **13 s**, of which the
resolver addon (`st.111477.xyz`) owns ~11 s and the scrape pass ~10 s (they run concurrently).

- `ScraperRegistry.scrapeAll` gained `earlyGrace` / `minCandidates` / `requireHeight`: it returns as
  soon as the batch is good enough (4 s grace, 4 rows, at least one 1080p-or-adaptive) instead of
  waiting out the slowest provider. A grace timer re-checks, because the fast providers can all land
  inside the window and the old check only ran when another scraper finished.
- First pass uses it; the rescue sweep does not (it is supposed to be patient).
- `_resolve` and `_scrapedCandidates` share a **10-minute per-title cache** of the resolved
  candidate list, so re-opening a film (resume, wrong stream, back-and-forth) skips both the scrape
  pass and the resolver: logged as `scrape skipped, N cached candidate(s)` /
  `N candidate(s) from the 10-minute cache (no search)`. Measured 8 s → and the 8 s left is the
  resume prompt and player start, not the search.
- A 429 now also **strikes the provider** (`_providerStrikes`), not just the URL: 111477 answers 429
  per release id, so every row of it was re-tried first on the next open.

### 0.29 4K HLS (movy/cno) went black on resume and server switches — 2026-11-22

Symptom: continuing a film, or switching servers mid-play, showed a **black picture with the duration
loaded**. Fresh playback of the same URL was fine.

**Reproduced** on the Realme (Spider-Man, movy `moon.goldenkite.top`): open at 165 s → playhead pinned
at `165415ms`, three `progress persisted` lines ten seconds apart, no advance. A seek to the same
offset wedged again ("retrying seek" → stalled).

Three defects, in the order they were found:

1. `ResumeController._sampleAwaiting` accepted **the position alone**: mpv's `--start` puts the
   playhead on the target, and that was read as "resume succeeded" while nothing decoded. It now
   enters `verifying` and demands the playhead advance; a frozen target earns a real seek before the
   stream counts as dead.
2. `PlayerSurface.open` passed `Media(start:)` for network URLs too. On these HLS sources that seek
   during open is what wedges the pipeline. Local files keep `start`; HTTP now opens at 0 and lets the
   controller seek once the demuxer is rolling.
3. mpv still cannot serve the offset on movy/cno — the seek lands and freezes. The screen now retries
   the **same source on ExoPlayer** before abandoning it (`_retryResumeOnMedia3`, one attempt per
   candidate, `keepResumeRetry` so the flag survives the re-entry).

**Verified** on the device: `resume: retrying the same source on ExoPlayer at 347764ms` →
`progress persisted 353837ms` → picture visible, corner line `exo dec:hw OMX.qcom` at 359 s.

### 0.28 111477 rows never play: the proxy serialises readers — 2026-11-22

The benchmark put `111477` first (6/6 coverage, 917 ms). That measured **listing**, not playback.

Its stream URLs are Cloudflare Worker proxies (`https://<worker>.workers.dev/d/<id>`). Every one
answers:

```
HTTP/1.1 429 Too Many Requests
Retry-After: 60
id busy - concurrency limit reached. retry after 60 seconds or solve captcha in browser.
```

One reader per release id; a contended id wants a **browser captcha**. Verified on both a 52.9 GB
remux and the 2.6 GB 1080p row, and still 429 after 45 s. Nothing a player can do — so the first
candidate in the list was guaranteed to fail and burn the stall window.

- `kCanonicalScraperOrder`: `111477` moved from first to last-but-two, with the reason in a comment.
  It stays in the list (a 4K remux is worth having when everything else is dead) but is never
  auto-first.
- `_onSnapshot`: a 429 / "too many requests" / "concurrency limit" error now fails the candidate
  immediately (`advance candidate`) instead of waiting out the 12 s stall.

### 0.27 StreamFree direct HLS is a decoy — tried, not possible — 2026-11-22

Question: can the app play StreamFree natively instead of in a WebView?

**Playlist: yes. Media: no.**

- `StreamFreeResolver.extract()` does produce a valid URL when the embed is fetched and exchanged in
  one go: `https://strmfree.st/live-externalcdn/<variant>/index.m3u8?_t=…&_ta=…&_e=…&_s=…&_sa=…` →
  `200`, `#EXTM3U`. Reusing tokens minutes later, or the wrong path (`live-cdn` vs `live-externalcdn`,
  picked from the key endpoint's `server_name`), returns 403 — that was the earlier confusion.
- Every segment the playlist lists is an **image**: `p19-oec-general-useast5.ttcdn-us.com/obj/...` →
  `200`, 3.1 MB, first bytes `89 50 4E 47` (PNG). Verified on a genuinely live match
  (Villarreal vs Barcelona, 5150 viewers), so it is not an idle-fixture artefact.
- Each entry carries a `#sf=` fragment pointing at
  `https://cdn1.strmfree.st/live/<variant>/<seq>.js?_s=…&_sa=…&_x=…`, which answers 403 to a plain
  HTTP client. The page pulls it with `@swarmcloud/hls` + jwplayer inside the browser.

So a plain HLS client (mpv, ExoPlayer, ffmpeg) would render nothing. **The embed is the only working
path**, and both `SportsController.resolveStreamsForEvent` and `SportsService.resolveStreamedLinks`
now hand the embed straight to the WebView instead of exchanging it for a playlist.
`test/live_streamfree_resolver_test.dart` keeps the evidence (`png=true ts=false`).

### 0.26 StreamFree sports had no streams at all — 2026-11-22

Symptom: the sports list filled in, every event opened with nothing to play.

**The API moved.** `/api/v1/streams` still returns 40+ fixtures, but `sources` and `live_sources` are
now always empty — the playable URL is handed over ready-made per event:
`iframe: https://strmfree.st/embed/soccer/venezia-vs-juventus1080p`. `/api/v1/sources/<key>` answers
`{"sources":[]}` for every key. The app read only the two dead fields, so every event had zero
streams.

- `loadStreamedMatches` now reads `iframe` and `additional_sources`, puts them on the event as
  `streams`, and clears `feedsPending` — tapping an event opens the site's own player in the WebView.
- `resolveStreamedLinks` keeps the old endpoint as a fallback and returns the catalogue embed when it
  answers empty. `rawSourceKey` carries it (`host|key|iframe`).
- Mirrors: the site publishes its list at `https://strmfree.link/api/domains` →
  `strmfree.pk`, `strmfree.st`, `streamfree.top`. `strmfree.pk` was missing from both the host list and
  `StreamFreeResolver.isStreamFree`.
- The direct-HLS path had two real bugs, fixed but not relied on: the token table is keyed by
  **variant** (`venezia-vs-juventus1080p`), not by quality, and the signature is
  `_t/_ta/_e/_s/_sa` (the code sent `_n=`, which does not exist). Media host is the key endpoint's
  `server_domain` (`cdn1.strmfree.st`). From the dev machine the CDN still answers 403 to a plain
  HTTP client, so playback goes through the embed; `_checkIsDirect` routes non-`.m3u8` URLs to the
  WebView.

**Verified**: `test/live_sports_probe_test.dart` — 41 events, 41 with streams, e.g.
`Venezia vs Juventus -> https://strmfree.st/embed/soccer/venezia-vs-juventus1080p`.

### 0.25 Auto quality floor: 1080p, 720p tolerance, sub-720p last resort — 2026-11-22

Auto used to start whatever the score ranking put first, so a 480p row could win a quiet race while
1080p rows sat further down the same list ("anything below 720p is last resort" — user).

- `ScraperRegistry._byQualityTier` partitions inside each language group: **1080p/untagged → 720p →
  sub-720p**. Untagged rows stay top tier because an HLS master is adaptive; pushing it down would
  hide the best sources behind a single 1080p rendition.
- `_autoCandidate()` picks the first ≥1080p, else the first ≥720p (logs `nothing at 1080p — tolerating
  720p`), else the first row at all (logs `last-resort`). Used by the initial auto-play, Resume and
  Start over.
- Every row is still in the source list and playable by hand — the floor decides the automatic pick,
  never what is offered. `test/auto_quality_floor_test.dart` pins both halves.

### 0.24 Server label + subtitle reliability — 2026-11-21

**The label under the title was the launch default, forever.** `_activeAutoServer` was only assigned
when a server was picked by hand (`_playServer`, `_playScrapedSource`), so every Auto path — including
every fallback — kept showing "Boise" while Miami was playing. `_play` now reads the provider tag off
the candidate title (`The Odyssey [VidZee]`) and updates the label with the stream that actually
starts. A hand-picked server keeps its own name, because PlayTorrio rows carry no tag.

**Subtitles.** Three changes, all about "it didn't load":
- `SubtitleService` retries each source up to three times with a 250/500 ms backoff (one timeout used
  to mean "no subtitles for this film"), and caches the merged list per title for 15 minutes — the TV
  reopens the same film and paid two round trips every time.
- `_applyExternalSubtitle` now tries up to three files of the same language, and treats "no new
  subtitle track within 3 s" as a failure: mpv accepts `sub-add` and then renders nothing when the
  file is malformed, which used to look like a silent no-op.
- Only after all three fail does it say "Could not load the <language> subtitle".

### 0.23 "You're Offline" was never a connectivity check — 2026-11-21

The profile gate printed "You're Offline / No profiles could be fetched" whenever `profiles.isEmpty`.
Profiles come from the local Drift table (`_db.profilesStream(ownerId)`), filled from
`profiles/{uid}` in Firebase only when `auth.canSync` — so a signed-out install has none however good
the connection is. The device was online the whole time (Wi-Fi `Sirait`, `VALIDATED`, ping 8.8.8.8
25 ms) and the log showed `firebase auth ready` with no sync activity.

Now: empty + signed in → "No profiles yet" + **Create profile**; empty + signed out → "You're not
signed in" + **Sign in** (`/auth`). Both keep the downloads shortcut and the guest link. The TV gate
says "No profiles on this device yet" instead of "You're offline". No connectivity package needed —
the app never had one, and inventing a probe would have kept the wrong claim.

### 0.22 Compatibility path for weak devices / Dolby Vision — 2026-11-21

Test device: **OPPO CPH1969, MediaTek mt6771 (Helio P60), Android 11**. File: `movie_157336.mkv`
(4.5 GB, `dvhe.08.03` = Dolby Vision profile 8.3). Symptom: our player showed nothing; VLC played it;
JustPlayer failed.

**What the log said.**
`MediaCodecVideoRenderer error … video/dolby-vision, dvhe.08.03 … format_supported=NO_EXCEEDS_CAPABILITIES`
— the SoC has no DV decoder. VLC plays the H.265 base layer in software.

**Three defects, in the order they surfaced.**
1. The fallback was gated on `_candidateProducedVideo`, which the container's duration sets — so a file
   that reports 2h49 and decodes nothing never triggered it. Errors containing
   `NO_EXCEEDS_CAPABILITIES` / `MediaCodecVideoRenderer` / `dolby-vision` now hand over on a local file
   no matter what the container advertised, and the watchdog judges on `hasVideo`, not duration.
2. Software decode alone rendered **black** (24 fps, 0 drops, no picture): `tone-mapping=spline` with
   `hdr-compute-peak` needs compute shaders that Mali-G72 cannot run. Compat uses `clip`, with
   `target-prim=bt.709`, `target-trc=bt.1886`, `target-colorspace-hint=no`.
3. Still black until the pipeline was forced to 8-bit: `vf=format=fmt=yuv420p`. `video-params.pixelformat`
   keeps reporting `yuv420p10` (that is the decoder output, before the filter chain), so it is not a
   signal that the conversion failed.

**API.** `PlayerSurface.forceToneMap` turns all of the above on. `Settings → Downloaded video player →
Compatibility (software decode, like VLC)` pins it. Independently, the player falls back on its own and
remembers for the rest of the run (`DirectPlayerScreen._hdrSurfaceBlocked`), so later titles open
straight on software instead of failing for five seconds first.

**Verified on the device**: `frames watch: gamma=pq hwdec=no pixfmt=yuv420p10` →
`dec:sw 24.0fps d0/v0`, picture visible, subtitles on.

### 0.21 Quality selector for HLS streams (up to 4K) — 2026-11-20

VyseTV lets the viewer pin a rendition; the app only had source rows. Added:

- `_loadHlsVariants` runs after every `open` on an http URL: it fetches the master and shows the
  selector **only** when the playlist is a real master (`#EXT-X-STREAM-INF`), deduped by height with
  the best bitrate per height, sorted 2160 → 360. A media playlist (most scraped URLs) leaves it
  hidden, so progressive files never see a dead control.
- Entry points: the phone's Audio & Subtitles dialog (`bottomLeftExtra` row, `Auto` / `1080p` / …)
  and the TV source dialog, where quality rows sit **above** the source rows.
- Applying differs per engine: mpv is handed the variant's own media playlist directly (so 4K works
  even though ranking caps candidates at `maxHeight`), while ExoPlayer gets
  `setQuality(height)` → `trackSelector.buildUponParameters().setMaxVideoSize(h,h).setMinVideoSize(0,h)`,
  so adaptive switching cannot climb back above the pinned height. `Auto` clears the constraints.

### 0.20 TV playback moved to ExoPlayer (zero-copy) — 2026-11-20

VyseTV plays the same Movy/Miami title smoothly on the same box, so the difference is the render
path: libmpv here used MediaCodec **copy-back** (`hwdec=auto-safe` → decoder → CPU → GL texture →
Flutter compositor), which is what drops frames on a Mali-G31 at 1080p.

**Change.** On a TV form factor, HTTP streams (and local files) now play through `Media3Surface`
(ExoPlayer):

- Kotlin: `Media3PlayerView` accepts a `headers` map and builds the right source per URL —
  `HlsMediaSource` (`.m3u8`), `DashMediaSource` (`.mpd`), `ProgressiveMediaSource` otherwise — each
  behind `DefaultHttpDataSource.Factory` with the provider's Referer/Origin/UA on **every** request.
  `media3-exoplayer-hls` and `-dash` added; ExoPlayer 1.5 has no `setMediaSourceFactory` on the
  instance, so the source is built explicitly.
- Dart: `Media3Surface.open` forwards `headers`; a subtitle chosen mid-playback re-opens the item
  with the file attached (ExoPlayer cannot add a track at runtime) at the same position.
- Routing: `_isTv && torrentHash == null` → `Media3Surface()` (TextureView keeps the Flutter OSD);
  torrents stay on libmpv (Stats chip + TorrServer loopback); local HDR still swaps to the
  SurfaceView variant.

**Unverified on the box** (no adb). If drops persist with `dec:hw`, the next lever is the
`hdrSurface` SurfaceView variant (native controller as chrome) rather than the Flutter texture.

### 0.19 Movy offered its worst qualities (2026-11-20)

`_shard` sorted the parsed rows **ascending** by quality and then took the first two:

```dart
out.sort((a, b) => _rankOf(a.title).compareTo(_rankOf(b.title))); // 480p first
return out.take(2).toList();                                      // keeps 480p + 720p
```

So every shard contributed its two **lowest** qualities and Movy never surfaced 1080p or 4K — while
VyseTV played 1080p from the same Miami shard. Fixed to sort descending; the live probe for The
Matrix now returns `4K` + `1080p` for Miami and Boise (it used to be `720p` + `480p`).

The stream itself was never blocked: from this network the 720p Miami playlist answers `200`
(`#EXTM3U`, fMP4 with `EXT-X-MAP`), the init is 1.2 KB and the first segment 2.6 MB, with the
scraper's `Referer: https://www.vidy.st/` headers. The CDN's media host is `pulsedesk.top`, not the
playlist host — mpv carries `http-header-fields` across both.

4K rows are filtered by the 1080p `maxHeight` gate (`RankOptions`), so the default pick is 1080p.

### 0.18 TV decode: HEVC was excluded from hardware for **streams** (2026-11-20)

VyseTV's Android TV build plays 1080p smoothly from the same Movy/Miami servers on the same box,
so the box and the network are both fine. Our stream path kept the phone's allowlist:

```dart
hwdec-codecs = 'h264,mpeg4,mpeg2video'   // HEVC deliberately absent
```

`auto-safe` therefore decoded every HEVC stream in **software** — a 2 GHz A55 cannot hold 1080p
HEVC, so it stuttered and the adaptive pick fell to 720p. Downloads had the same problem one step
earlier (fixed in §0.16).

**Fix.** The allowlist now follows the device: `preferHardwareSdr` (TV form factor) →
`h264,hevc,mpeg4,mpeg2video,vp8,vp9,av1` for **streams and local files**; phones keep the narrow
list. The flag is also set on the surface created in `initState`, which is the one streams use —
before this it was only set in `_swapSurface` (local files).

Still fps-gated: if the hardware path cannot hold 85 % of the source rate the player reopens in
software and the status line shows `dec:sw`.

### 0.17 "App crashes on launch" on the TV box = 32-bit ABI (2026-11-19)

The APK built with `--target-platform android-arm64` looks multi-ABI (media_kit ships
`libmpv.so` for every ABI) but contains **`libapp.so` and `libflutter.so` only under
`arm64-v8a`**. On an `armeabi-v7a` userspace — the common case for cheap S905X4 Android TV 11
boxes — the app cannot start at all: it dies on launch before any Dart runs.

Check an APK before blaming the code:

```bash
unzip -l app-release.apk | grep "lib/armeabi-v7a/" | grep -E "libapp|libflutter"
```

Empty means that APK is arm64-only, whatever else the listing suggests.

**Build for a TV box:** drop `--target-platform` (universal APK, ~100 MB, all ABIs):

```bash
flutter build apk --release --dart-define=LOG_TO_FILE=true
```

### 0.16 TV box: local SDR was forced into software decode (2026-11-17)

**Symptom.** On an Amlogic **S905X4** Android TV box (2 GB RAM), the app appears capped at
720p. **JustPlayer plays the same 1080p HEVC file smoothly**, so the SoC is not the limit.

**Cause.** `_applyPerformanceTuning` forces **software** decode for every SDR local file
(`mode=no`), because MediaCodec copy-back cost ~9 fps on the test phone. That is a phone symptom;
on a 2 GHz A55 with no real CPU headroom, software 1080p HEVC runs at ~15-25 fps, which reads as
"this box cannot do 1080p". The SDR backstop then *confirmed* it by reopening in software whenever
the frames were SDR — regardless of whether hardware was actually slow.

**Fix.**
- `PlayerSurface.preferHardwareSdr` — set from `isTvProvider` in `_swapSurface`. On a TV the
  `auto` SDR path now picks `mediacodec-copy`; phones keep the software default.
- The SDR backstop is **fps-gated**: it samples `estimated-vf-fps` against `container-fps` over
  ~5 s and only reopens in software when the hardware path holds **< 85 %** of the source rate.
  If the fps properties are unreadable it stays on hardware instead of guessing.
- The player's status line (previously debug-only) is now always drawn and ends with
  **`dec:hw`** / **`dec:sw`**, so a device with no adb and no log access still shows which decode
  path ran.

**Not yet verified on the box** (no adb: developer options are provider-locked). The APK for
sideloading is copied to `C:\Users\user\Downloads\tmovies-tv\tmovies-tv-release.apk`.

## 0. HISTORICAL §0 (2026-11-15) — playback, downloads, Media3

> **Superseded in part:** local files no longer all go to Media3 — the engine is chosen per file
> (HDR → Media3 SurfaceView, everything else → libmpv). See §0.0.2 and §0.0.3. The notes below
> remain accurate for the Media3 platform view, the OSD and the downloads/subtitles paths.

### 0.1 TL;DR

- Downloads and subtitles are implemented: VidVault/111477/mirrors, 429 backoff, MP4 container support, integrity checks, subtitle backups, offline local resolution, OpenSubtitles legacy REST + Stremio v3 with `movieHash`.
- Downloaded/local files now play through **Android Media3/ExoPlayer** in a Flutter `PlatformView` (`tmovies/media3`); streams and torrents still use the existing libmpv `PlayerSurface`.
- Media3 local playback is device-verified on the weak Realme (1080p HDR): correct rich colors, embedded and downloaded subtitles render, English DTS-HD MA track selected, pause/seek/Audio & Subtitles dialog work. **The picture was still SDR underneath on that build — see §0.6 for the real HDR fix and the UI trade-off it forces.**
- Tap-to-show/tap-to-hide controls works again. The key fix: the native ExoPlayer `PlayerView` must be disabled for touch (`playerView.isEnabled = false`); otherwise it swallows every Flutter tap.
- Resume is now one tap: the dialog shows `Starting the stream…` / the player shows `Connecting to torrent swarm…`, actions disable, and playback starts automatically when candidates resolve. Verified on a torrent resume.
- **Not yet verified:** the latest APK on the OnePlus (`CPH2747`), and 4K HDR color/motion with Media3. The OnePlus had only an older build installed before it went offline again.
- Latest APK: `build/app/outputs/flutter-apk/app-release.apk`, **63,778,850 bytes**, built **2026-11-16 21:06** (release arm64), installed on the OnePlus `3B15CQ0147B00000`.
- **§0.0 lists three OPEN defects. Read it before touching the player.**

### 0.2 What changed this session

- `android/app/build.gradle.kts`: added `androidx.media3:media3-exoplayer:1.5.1` and `media3-ui:1.5.1`.
- `Media3PlayerView.kt`: PlatformView ExoPlayer, `DefaultTrackSelector`, track selection by `"groupIndex:trackIndex"`, 250 ms state events on `tmovies/media3/<viewId>`, preferred audio language `"en"`.
  - `playerView.isEnabled = false`, `isFocusable = false`, `isFocusableInTouchMode = false` — required so Flutter owns taps and D-pad.
  - Uses TextureView, not SurfaceView: a SurfaceView inside this virtual-display PlatformView renders black.
- `media3_player_view.xml`: PlayerView with `surface_type="texture_view"`, controller disabled.
- `MainActivity.kt`: registers the `tmovies/media3` view factory; keeps 120 Hz pin and HDR color-mode helpers.
- `lib/core/media/player_surface.dart`: new `PlaybackSurface` interface and `ExternalSubtitleFile`; libmpv `PlayerSurface` implements it via `buildVideo()`.
- `lib/core/media/media3_surface.dart`: ExoPlayer surface; opens local files with side-loaded SRTs, exposes audio/subtitle tracks, selection, speed, subtitle delay no-op, and preserves a pending external-subtitle choice made before `open`.
- `lib/features/player/direct_player_screen.dart`:
  - Picks `Media3Surface` when a completed local file exists; otherwise libmpv (streams/torrents).
  - Full-screen Flutter tap layer above the video and below the controls; toggles controls both ways; double-tap seeks +/-10 s.
  - Resume dialog now sets `_resumeStarting`, disables both actions, shows a spinner, keeps the prompt if candidates are still loading, and auto-starts via `_resumePending` / `_startOverPending`.
  - `showSubtitleSync` is false for Media3 (ExoPlayer has no text-time offset); Sync remains for libmpv.
- Player quality fixes from earlier remain in `player_surface.dart`: software decode default for local libmpv, `video-sync=display-resample`, `audio-channels=stereo`, HDR tone-mapping settings, 120 Hz hold/release, optional diagnostics.
- Experimental flags still in the tree, all default off: `DIRECT_VO` / `kDirectVideoOutput`, `HDR_HINT`, `SKIP_LOOP_FILTER`, `PLAYER_DIAGNOSTICS`, `LOCAL_SW_DECODE`.

### 0.3 Verified / remaining

Verified on weak device `1ef0c21b0013` (Realme RMX3888):

- Local Media3 playback of Interstellar: colors match the VLC/JustPlayer reference (rich greens/skin), subtitles render, pause and seek work.
- Audio & Subtitles dialog opens; `en · DTS-HD MA 5.1` selected, Spanish track available; embedded subtitle list present; no Sync row for Media3.
- One tap on Resume starts a torrent stream; `Connecting to torrent swarm…` shown, then video plays.
- Tapping the video/letterbox toggles controls on and off.

Remaining, in order:

1. **HDR pipeline DONE (§0.6)** — the 4K HDR Interstellar now reaches the display as HDR10 (`hdrSdrRatio 4.93`, `dataspace=BT2020_ITU_PQ`). What is left here is the **user's visual judgement** on the OnePlus, plus deciding the player-UI question in §0.6 (native chrome vs translucent window). Motion/frame pacing on the 4K 24p file still unjudged.
2. If TextureView loses HDR on the OnePlus (washed/clipped), a SurfaceView/hybrid PlatformView path is needed. SurfaceView in the current virtual-display setup is black; use `PlatformViewLink` + `AndroidViewSurface` / expensive AndroidView, verify z-order and input.
3. Confirm Media3 selection of a downloaded external SRT/backup (`English (2)`) in the dialog; confirm switching to Spanish audio.
4. Run `flutter analyze` and `flutter test` after the player changes. Known pre-existing suite failures: app_update, streamfree_integration, tv_dialog (x4), tv_osd (7 total).
5. Cleanup/decide: remove or keep the direct-VO/HDR experiment flags; consider moving HTTP streams to Media3; implement ExoPlayer subtitle delay or keep Sync hidden.

### 0.4 Devices and commands

- Weak: `1ef0c21b0013` (RMX3888, Android 16), USB. Root via KernelSU available.
- Strong: OnePlus CPH2747, Android 17, wireless only. mDNS last gave `192.168.100.190:5555`; serial is `adb-3B15CQ0147B00000-G2BkSr._adb-tls-connect._tcp.`. It drops off Wi-Fi often; `adb connect 192.168.100.190:5555` then re-check `adb devices -l`.
- adb: `C:\Users\user\AppData\Local\Android\Sdk\platform-tools\adb.exe`.
- Install: `adb -s <serial> install -r build\app\outputs\flutter-apk\app-release.apk`.
- Launch: `adb -s <serial> shell am start -W -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity`.
- Downloads dir: `/sdcard/Android/data/com.tmovies.flutter/files/downloads/` (`movie_157336.mkv` Interstellar 4K HDR HEVC, `movie_85.mp4`, `tv_1434_24_*`).
- Build: `flutter build apk --release --target-platform android-arm64`.
- Note: logcat works on the weak Realme (used for Media3/video codec checks); older §8 claims logcat is empty and may be stale.

### 0.5 Gotchas

- Continue Watching can resume the **torrent** source even when a downloaded file exists. For Media3 tests always start from the Downloads sheet/offline entry.
- Do not re-enable touch on the native PlayerView: Flutter controls stop receiving taps.
- `Media3Surface.setSubtitleDelay` is intentionally a no-op; ExoPlayer has no per-track text delay. Sync UI is hidden only for Media3.
- Media3 uses a pending external subtitle path across `open`; clear it if a different title is ever opened on the same surface.
- If the player shows `Connecting to torrent swarm…`, that is the torrent/mpv path, not Media3.
- 120 Hz is pinned by `DisplayChannel.holdVideoRefresh` while the direct player is open.

---

### 0.6 HDR — root cause, fix, and the surface trade-off (2026-11-15 evening)

**Symptom:** 4K HDR Interstellar in this app (Media3, local file) looked dark, desaturated and green next to VLC / JustPlayer / VyseTV playing the same file — the classic "PQ displayed as sRGB" look.

**Cause — the surface, not the decoder.** The `tmovies/media3` PlatformView was a **virtual display** and `PlayerView` used `surface_type="texture_view"`. Both mean the decoder's HDR10/PQ buffers get sampled into an sRGB GL texture by Flutter's compositor, which throws the HDR metadata away. ExoPlayer had happily picked the hardware decoder (`c2.qti.hevc.decoder`, `hvc1.2.4.H153.90 3840x2160`) all along.

**Fix:** hybrid-composition PlatformView (`PlatformViewLink` + `AndroidViewSurface` + `PlatformViewsService.initSurfaceAndroidView`) and a real `SurfaceView` (`res/layout/media3_player_view_surface.xml`, `surface_type="surface_view"`). `media3_player_view.xml` keeps the TextureView variant for the non-HDR path; the Dart side picks by `hdrSurface` in `creationParams`.

Verified on the OnePlus `CPH2747` (2000-nit panel):

```
dumpsys display        hdrSdrRatio 4.9260006          (was 1.0)
dumpsys SurfaceFlinger dataspace=BT2020_ITU_PQ, hdr10=true, hdr10plus=true
logcat -s TMoviesMedia3 surface=SurfaceView display=Built-in Screen hdrTypes=[1,2,3,4] maxLum=2000.0
                        video codecs=hvc1.2.4.H153.90 3840x2160 (colorTransfer=null: MKV carries colour in the bitstream)
                        video decoder=c2.qti.hevc.decoder
```

**The cost, and why the player UI changed.** A SurfaceView only works under hybrid composition, and hybrid composition composites the native view **above the Flutter canvas** — so no Flutter widget (OSD, tap layer, dialogs) can be drawn over the video. Flutter's `EnableHcpp` meta-data was tried: HDR survives, but the HCPP surface also lands on top and additionally swallows every tap. Therefore:

- HDR mode (`--dart-define=MEDIA3_HDR_SURFACE=true`, **opt-in, default off**) lets Media3's own
  `PlayerView` controller own the on-video chrome: play/pause, ±10 s, seek bar, timecode.
  Tried as the default and reverted the same evening: it loses the app's own OSD, which is what
  the user actually uses (subtitles, speed, audio, brightness). **Default is therefore the
  TextureView path — SDR picture, complete Flutter player.**
- Flutter keeps the tap gesture and asks the controller to show/hide over the channel (`toggleControls`); the view reports `controlsVisible` back so `IgnorePointer` releases the touches while the native seek bar is up (verified: dragging it moved playback 108 s → 162 s).
- The Flutter OSD (top bar, brightness, lock, centre transport, bottom controls), its Audio & Subtitles dialog, the server menu and the resume prompt are **skipped in this mode**. Resume silently continues from the stored position instead of asking, because an invisible dialog would strand the user.
- `--dart-define=MEDIA3_HDR_SURFACE=false` restores the TextureView path exactly (SDR picture, Flutter OSD).
- System BACK still exits the player (verified: lands back on Downloads).

**2026-11-15 night — mpv local-path experiment (`LOCAL_MPV`, test builds only).**
Two findings: (1) downloads play via `Media3Surface`, so the new Settings → Local video decode
modes never applied to them — that is why toggling changed nothing. (2) With `LOCAL_MPV=true` the
4K file goes through mpv software decode: colour tags intact (`bt.2020`/`pq`, `sig-peak` 6.1),
`decoder-frame-drop-count=0` at 23.976 on the OnePlus, and frame review (daylight interior,
dust-storm exterior) grades correctly — no crush, no clip. Tone mapping for the local path is now
`spline` + `hdr-compute-peak=yes` (`clip` + static peak rendered dark). Hardware copy-back on HEVC
still unverified on the weak Realme (offline); `hwdec-codecs` now includes `hevc` for the two
hardware modes so they actually engage. **Verified 2026-11-15 night on the OnePlus:**
`mediacodec-copy` active (`hwdec-current=mediacodec-copy`), colour tags intact through copy-back
(`bt.2020-ncl`/`bt.2020`/`pq`, 8-bit `nv12`), `tone-mapping=spline` + per-frame peak grades
correctly (daylight cornfield: exposed, natural, no crush/clip/banding), 0 drops at 23.976.
Two own-bugs found on the way: the setting never applied to downloads (they play via Media3,
not mpv) and `kLocalSoftwareDecode=true` short-circuited every hardware mode for local files.
Shipped to the OnePlus as a normal build with `LOCAL_MPV=true` (63,617,214 B, 22:57); Media3
remains the compiled-in default (`kLocalMpv=false`). Weak-device perf still open.
**2026-11-16 — SDR backstop shipped.** 1080p HEVC SDR (Raiders) ran the vf chain at ~9fps
on `mediacodec-copy`, constant stutter. Root causes found by measurement: (1) the file carries
colour only in bitstream VUI, so the container probe reports unknown; (2) `video-params` arrives
as a JSON string, not a Map — the first backstop read it wrong and never fired. Fix: post-open
gamma check reopens once in software at the same position with subtitles kept; verified
`hwdec=no`, `estimated-vf-fps=23.976` on Raiders. 4K HDR stays on copy-back (0 drops, correct
grade). Shipped as the normal build with `LOCAL_MPV=true` (boots to home).
still unverified on the weak Realme (offline); `hwdec-codecs` now includes `hevc` for the two
hardware modes so they actually engage. Per-title HDR switching / weak-device perf still open.

**Tried and failed — do not repeat:** Flutter's `TransparencyMode.transparent` (override
`getTransparencyMode()` in MainActivity) + a translucent window theme + `setZOrderMediaOverlay(true)`
on the Flutter surface. The engine does render with alpha and HDR stays on, but Flutter still paints
the route underneath the player, so the transparent player screen shows the **Downloads list**, not
the film. The video layer is only reachable when nothing Flutter paints covers it, which needs a
window with no routes below it.

**Options for HDR + the app's controls (not started):** (a) native chrome via
`app:controller_layout_id` with native audio/subtitle/speed/brightness dialogs; (b) a dedicated
translucent player Activity (its own engine/route, nothing beneath it) hosting the Flutter OSD over a
native SurfaceView. Both are real work; no cheaper trick exists at the Flutter platform-view layer.

---

## 1. Historical P2P TL;DR (2026-11-05)

- RBTV+ (`com.rblive.app` 3.0.323) plays some feeds only over WebRTC datachannels from other viewers, never HTTP to the CDN (`libdatachannel_wrapper.so` + SwarmCloud/Cdnbye `com.p2pengine.sdk.P2pEngine`).
- This app ships the same native engine (`packages/flutter_p2p_engine`) behind a local HTTP proxy (`127.0.0.1`). Proxy works, signalling works, still 0 peers.
- This session implemented the RBTV+-faithful fix first (§3), rebuilt, re-ran the on-device self-test. Result: still `connected=false peers=0`; the local proxy now surfaces the real upstream error (§4).
- `videoId` question is closed — it is fixed. Next hypotheses in order: (a) token bound to RB package identity, (b) per-play init vs init-once at app start, (c) headers/Referer ACL on the CDN side (newly visible, §4).
- **Second session (2026-11-05 evening): header + engine-config parity is now fully implemented (§3.2)** — live iframe domains/tracker/signal lists from `/api/common/params`, exact calcRBHeaders set, 20 peers/caches/timeout/geoIpPreflight/null tag, headers re-asserted per parse. Device result on a live `/hedy/` feed: playlist 200 via proxy, still `peers=0`. Socket snapshots show no tracker/signal connection at all, and the SDK tracker provably sends package name + signing-cert SHA-1 + app label in the announce (§3.3) — **package/signature binding is now the top hypothesis**; the decisive `applicationId` test is §9.1.

## 2. The two URL families

| Family | Example | Direct HTTP result | What plays it |
|---|---|---|---|
| `http://play.10xstm2.top/hedy/sx_<feedId>/index.m3u8` | FC Osaka vs Roasso Kumamoto `919921`; Auckland test `sx_924491` | Playlist `200`; segments `401 WWW-Authenticate: Basic` | **Swarm only** |
| `http://ts77.3xstm2.one/super/3x_<feedId>.m3u8` | Bengaluru B `922146`; self-test `3x_892702` | `403` raw (Tengine ACL) | Signed `/super/` proxy (built) **and** swarm |

The `/super/` path is solved without P2P (§5). It does not close the 401 on `/hedy/`. The credential that would (`f100` in `/api/stream/detail`, params cipher) is still unsealed. Device-observed RBTV+ behaviour: 7 TCP sockets, none to `*stm2.*`; 3 UDP (ICE + connected); `libdatachannel_wrapper.so` loaded; no HTTP segment fetches to the CDN at all.

## 3. What changed this session (2026-11-05, P2P)

### 3.1 `videoId` — was `null`, now RBTV+-faithful

| | RBTV+ (works) | This app before | This app now |
|---|---|---|---|
| Producer | `P2pEngine.init(token, P2pConfig…)` at **app start**, init-once | `FlutterP2pEngine.init(...)` **per play** | unchanged |
| URL in | `parseStreamUrl(url, videoId)`, `videoId = UrlTools.genChannelIdFromM3u8(url)` | `parseStreamUrl(url)`, `videoId = null` | `parseStreamUrl(url, videoId: genChannelIdFromM3u8(url))` |

`genChannelIdFromM3u8` mirrors `tool/rb_out/sources/com/rblive/common/utils/UrlTools.java:54`: strip `http.*?/token-.*?/` → `pxp240717/`, then strip `\?.*`.

Files touched:

- `lib/data/p2p/p2p_engine_service.dart` — added `genChannelIdFromM3u8()`; threaded `videoId` through `SwarmCloudAdapter.parse(url, {videoId})`, `localUrlFor()` (2-pass), `parseForTest()`. Native already supported it — only the Dart service was not sending it.
- `test/p2p_engine_service_test.dart` — fake adapter records `lastVideoId`; new tests assert `localUrlFor` passes the URL-derived swarm key (never null) and `genChannelIdFromM3u8` mirrors `UrlTools.java:54`.
- `packages/flutter_p2p_engine/android/src/main/kotlin/com/swarmcloud/flutter_p2p_engine/MethodHandler.kt` — removed the Android API ≥ 35 hard-block ("`libdatachannel_wrapper.so` incompatible"). Proof the block was spurious: `libdatachannel_wrapper.so` sha256 identical in RBTV+'s APK and this app's debug APK: `8684be49f10d663ef235f89b37f67eb770f5a02996a66ff6517d8dc695e2fcbb`.
- `lib/dev/p2p_selftest.dart` — logs a body excerpt for the self-test HTTP status, not just status/length.

### 3.2 Header parity — IMPLEMENTED 2026-11-05 (second session)

Recovered investigation anchors: `lib/services/sports/rblive_service.dart:140-146` `playHeaders(session)` → `User-Agent`, `Origin: https://www.rbtv77.com` (line 119), `Referer: $origin/`, `Accept: */*`, `rb-session` when present; `HlsInjectManager.java` `calcRBHeaders` (232-242) + `getPlayerHeadersByIframe` (252-270); `PPManager.java` `p2pProxy` (676-697), `viaRB` (528-532), `globalInit` (584-601), `commonConfigBuilder` (321-333); `UrlTools.java:145-156` `signPlayUrl` (literal replace of `https://<host>/` — a **no-op for `http://` feeds**, so the signed-URL theory for `/hedy/` is dead; `videoId` for an http feed is the raw URL in both apps).

What RBTV+ actually sends the engine (viaRB path): `calcRBHeaders()` = `basicConfig.rbHeaders` + app UA, then a random iframe referer/origin **overwrites** both — final set is exactly **{User-Agent, Referer: https://\<iframe>/, Origin: https://\<iframe>}**. No `rb-session`, no `Accept`, no rbtv77 origin.

Implemented:

- `RbLiveParams.fromParamsJson` (`lib/services/sports/rblive_proxy.dart`) parses the live `/api/common/params` document for `common:web:client` → `trd.iframePlayerDomains` and `common:p2p:v3` → `swarmcloud-app` provider (token, AppTracker announces, SG main / HK backup signal lists — the AS mapping `PPManager.currSignals` resolves). The old hardcoded list was **stale**: `mimi01eo.fut0newsiryroquite.cfd` is gone from the live list; live (2026-11-05) adds `jack01eo/jack03eo.m8ow6pride8nly2qearly.cfd`. `test/rblive_params_test.dart` pins the live shape.
- `rbHlsHeaders` now returns exactly the calcRBHeaders set (UA passthrough, random iframe referer/origin from the live list, drops `rb-session`/`Accept`/rbtv77). Player + self-test load `RbLiveParams` and pass it to `ensureStarted(headers, params:)`.
- Engine config parity (`PPManager.commonConfigBuilder` verbatim): `maxPeerConnections` 12→**20**, `diskCacheLimit` 2 GB, `memoryCacheCountLimit` 20, `downloadTimeout` 12 s, `geoIpPreflight` true, `useStrictHlsSegmentId` false, **no custom tag** (RBTV+ `withTag(null)`; plugin default was `"flutter-1.3.0"`). Plugin now also forwards `announces(array)` + `signalsConfig(main, backup)` lists (RBTV+ `globalInit` passes lists; we passed a single announce + single signal). `MethodHandler.kt` numeric casts made `Number`-tolerant (latent crash: Dart sends `diskCacheLimit` as `Integer`, Kotlin cast to `Long`).
- `setHeaders` before every parse pass (`localUrlFor`, `parseForTest`) — RBTV+ `p2pProxy` sets headers immediately before `parseStreamUrl`; the re-parse-without-headers gap is closed.
- `_switchStream` now uses the same ladder as `initState` (super → proxy, P2P → `_openViaP2p`, else direct) — previously every source switch played direct.

Device result (Realme `1ef0c21b0013`, 2026-11-05): live params load (`iframe=4 announces=2 signals=3/2`), engine starts with the lists, headers logged exactly as intended (`Referer: https://jack01eo…/` / `tim01bp…/` per run). Live `/hedy/` feed `sx_922262`: playlist via proxy **200** with advancing media sequence, segment via proxy 400, **still `connected=false peers=0 p2p=0 cdn=0`** over 24 s. Raw `/super/` self-test still 403 Referer ACL (expected — no token path; that family is solved by the signed proxy, not P2P).

### 3.3 Why 0 peers is now a package-identity suspect (SDK evidence)

`com.p2pengine.core.tracking.j` (tracker, in `tool/rb_out/sources/…/tracking/j.java`) builds the announce from the **host app**: `getPackageName()` (233-237, handed to the tracker helper), the **SHA-1 fingerprint of the app's signing certificate** (859-879), and the **app label** via `loadLabel` → `app` (985-993), plus `device=android-native`, `type`, `channel`, `version=3.13.6`. If SwarmCloud binds token `wMbDNH14R` to RB's package/signature, our `com.tmovies.flutter` + our key can never announce — consistent with everything observed: CDN playlist fetch works (headers proven), UDP sockets are created (ICE gathering) but no connected UDP, and `ss -tunap` (root) snapshots during the self-test show **no TCP connection to any `*openaocommunities*`/`*meshify*`/`*swarmcloud*` host** (only RB API, Firebase, and CDN fetches) — the tracker/signal join never completes. `logcat` and `tcpdump` are both unusable on these devices (logcat empty; `/system/bin/tcpdump` is a 1024-byte zero stub), and the SDK persistent log lands nowhere readable, so the announce response itself cannot be read directly.

Decisive next experiments, cheapest first:
1. **applicationId test:** build a debug variant with `applicationId "com.rblive.app"` (add it to `android/app/google-services.json` so the google-services plugin accepts the build; namespace stays `com.tmovies.tmovies_flutter`), install, re-run the `/hedy/` self-test. Peers appear → package-name binding only (signature not checked); still 0 → signature binding, and RB-token P2P from any other build is dead.
2. **RBTV+ control:** RBTV+ (`com.rblive.app`, installed on the Realme) playing the same live `/hedy/` match — if it also shows 0 peers, the swarm for that feed is empty and the parity work above may already be sufficient. Mind the rewarded-ad gate; `am force-stop` when done.
3. If (1) shows signature binding: only unsealing `f100` (§9.4 of the old list) or an own SwarmCloud token (empty swarm — pointless) remains for `/hedy/`.

**Results (2026-11-05 evening, Realme):** (1) **Done — still 0 peers.** Debug build as `com.rblive.app` (live `/hedy/` `sx_920224`): playlist 200 via proxy, segment 400, `connected=false peers=0` for 24 s; socket snapshot identical to before (no tracker/signal TCP). Package name alone is NOT the binding (or not sufficient). (1b) **Label test — still 0 peers.** `android:label "RBTV+"` (normal package id, live `/hedy/` `sx_920861`): same result. (2) **Done — RBTV+ plays.** Same device/network: RBTV+ played the live CEV beach-volley `/hedy/` feed (screenshot-verified real video, score 16–10), with sockets to the tracker/signal hosts (`[2606:4700:3033::ac43:c365]:443` ×2 = `vip1/sg1.openaocommunities.top` exactly, plus connected UDP) and its own `127.0.0.1` proxy pair. Empty-swarm theory is dead for that match class; RBTV+ joins, we never even connect. (3) SDK-version test **infeasible**: `p2p_engine:3.13.6` is not published to SwarmCloud's Maven repo (only `latest.release` → 3.14.0); pinning fails at resolve. **Conclusion: the remaining identity differentiator is the signing-certificate SHA-1 fingerprint in the announce** (`j.java:859-879`) — unreplicable without RB's private key. RB-token P2P from any other build is effectively dead; `/hedy/` now depends on unsealing `f100` (§9.4) or accepting that RBTV+ itself is the only client. All TEMP changes (applicationId, google-services entry, label, SDK pin) were reverted and diff-verified; RBTV+ was restored via `su -c 'pm install'` (plain `adb install` hangs on ColorOS's installer UI — use root `pm install` for APKs on the Realme). RBTV+ does not autoplay: after the ad, tap the centre of the video area (~540,350) to start playback.


### 3.4 Website (web client) investigation (2026-11-05 night)

User asked about `https://site04.superabbit77hd.skin/`. Findings:

- **Web API = same backend, same URLs.** Web client talks to `https://apis-data10.tcpwe138stya.ru` (vs app's `tcllu137fien.ru`) with the same protobuf paths. Live comparison on `sx_925960`: web and app `stream/detail` return the **identical** `/hedy/` URL. No different credential.
- **Web player does P2P.** The web bundle (`statics1.tcpwe138stya.ru/statics/d8a5714a214.js`) uses the same `/api/stream/detail` → `PBStreamResp` and tracks `totalP2PDownloaded`/`totalP2PUploaded` stats. Its provider is `swarmcloud-web` (WebTracker `vip1.openaocommunities.cfd/sbs`, `.cfd` signal clusters — already in `/api/common/params`). No `swarm`/`cdnbye`/`datachannel` strings in any downloaded chunk — the engine is obfuscated or in an unlisted chunk.
- **Native SDK + web provider endpoints: still 0 peers.** `--dart-define=P2P_WEB_PROVIDER=true` (WebTracker announces + `.cfd` signals, `P2pEngineService.webAnnounces/webSignalMain/webSignalBackup`) on live `sx_925960`: playlist 200, segment 400, `peers=0`, no tracker socket. The native SDK sends package/cert on *both* trackers, so endpoint choice doesn't dodge the cert binding.
- **Browser automation is blocked.** Headless/headed Chromium (even stealth) gets the document blanked to `about:blank` by the site (anti-bot/mirror redirect); the statics JS is Cloudflare-challenged without a Referer header (with Referer they download fine). Website playback could NOT be verified from the PC.
- **Untested, decisive:** phone Chrome (real UA, real WebView) playing a live match on site04. If the web player joins the swarm from Chrome (no cert in browser identity), embedding their web player in our WebView (the streamed.pk pattern) becomes a viable `/hedy/` path.


### 3.5 Website player verified playing `/hedy/` (2026-11-05 night)

User asked about the website. On the Realme in **Brave** (real UA, Shields on): `site04.superabbit77hd.skin/live.html` → CEV beach-volley row → player page `.../id/volleyball/center-court-2265812/live-vs-cev-beach-volley-european-cup-2026-final.html` → **video plays live** (screenshot-verified, feed clock 07:27). Chrome (without Shields) hijacks the tap to a gambling ad site — use Brave.

- **Web API = same URLs** (§3.4): web `stream/detail` returns the identical `/hedy/` address; no new credential.
- **Web P2P joins without cert.** While the web video plays, Brave holds TCP to `[2606:4700:3032::6815:224b]:443` (= `vip1.openaocommunities.sbs`, the **WebTracker** announce) plus more CF-range tracker/signal hosts and **connected UDP** (WebRTC/QUIC) — no package, no signing cert, browser identity only. Our native SDK was already tested against these web endpoints (`P2P_WEB_PROVIDER=true`): still 0 peers, no tracker socket — the native SDK stamps app identity on both trackers.
- **PC automation is blocked** (document blanked to `about:blank` even stealth; statics JS needs a Referer header) — phone Brave was required for this test.
- **Product path for `/hedy/`:** embed their web player in our WebView (streamed.pk pattern: `SportsEmbedAutoplay` + `AdShield` already exist). Needs the web player-URL construction from the **web API** (`apis-data10.tcpwe138stya.ru`, same protobuf paths — match detail page per live match) and an autoplay tap (player starts paused, like RBTV+). Their ads + mirror rotation are the fragility cost. NOT STARTED.

**IMPLEMENTED (2026-11-06, device-verified):** `lib/services/sports/rb_web_player.dart` builds `{mirror}/id/{sport}/{leagueSlug}-{matchId}/{titleSlug}.html?icg=SUQ(ID)` (verified against the CEV URL; mirrors site04/05/06) and resolves a feed to its match page via the web API — fast path (`resolveMatch`, ~6 s) uses `matchId`/`sportType` carried on `SportStreamSource` from `resolveStreams`; scan fallback is parallel (concurrency 3 — 8 gets throttled and silently misses) with a 45 s deadline. `SportsPlayerScreen`: `useP2p` feeds now go `_openViaWebEmbed()` (WebView + embed UA + autoplay script + ad shield; native engine kept as fallback). **Live women's basketball (`sx_922314`) plays in-app** — one tap on the player (their player needs a gesture; RBTV+ behaves the same). Their in-player watermark ads remain (page-level, not shield-removable). Tests: `test/rb_web_player_test.dart` (6). Full suite 543 passed. Release rebuilt + installs/launches.

**Ad-banner fix (2026-11-06, same night) — user-reported top banner cropping ~2/5 of the web-embed screen.** Root causes found and fixed in `lib/core/ad_shield.dart` + `sports_player_screen.dart`:
- The injected script had a **JS syntax error** (`/^https?:\/\//i` — invalid regex flags) that killed the ENTIRE shield silently since it was written; JS now extracted + `node --check` verified in CI-ish fashion by hand.
- The shield was only injected on `onPageStarted` (empty shell doc; SPA swaps DOM without reload) — now also on `onPageFinished` + late re-injections at 3 s/8 s, and the one-shot `__tmAdShield` early-return guard was removed (re-arms per injection), same for `SportsEmbedAutoplay`'s guard (autoplay polling is why embeds now start without... one tap still needed — their player needs a gesture regardless).
- Banner removal is geometry-based (their creatives are divs, zero iframes/videos in main doc pre-play): external-link wide divs, div banners above the player, in-player overlay boxes (img/iframe/canvas/bg), iframe banners; player-safe guards (never hide anything containing <video>, collapse only banner-sized parents, text>300 and same-site-anchor keep-guards so `__main` wrappers + header/footer survive).
- Verified on device across repeated runs: big top banners (BOLA808 class) removed, player intact and playing, no white-box placeholders (parent-collapse guards by parent size). **Residuals:** rotating top strips of some families + in-player watermark boxes (their creatives mount post-play inside structures the main document can't reach, likely cross-origin player iframe) — adversarial long tail; top strip sometimes present.
- Device doze note: the Realme enters `Dozing`/dreaming lockscreen within ~30 s idle (`mWakefulness=Dozing`) — black screenshots/log freezes are the SLEEPING DISPLAY, not a hang (`svc power stayon true` + `input keyevent 224` to wake).


**120Hz mode (2026-11-06).** Opt-in "High refresh rate" toggle (Settings → Interface, persisted as `high_refresh_rate`, default off). `tmovies/display` channel (`MainActivity.kt`) pins the window to the fastest display mode (`preferredDisplayModeId` + `preferredRefreshRate`; public API, no hidden calls) and releases it when off; `lib/services/display_channel.dart` applies at startup post-frame and immediately on toggle (snackbar reports the applied rate). Device-verified: window attrs show `preferredRefreshRate=120.00001`, log `display: highRefresh=true applied rate=120.0`, auto-applies after relaunch. Tests: `test/high_refresh_setting_test.dart`. Note: the Realme reports 120Hz primary by default, so there the mode is mostly a no-op safeguard; it matters on panels/battery-savers pinned at 60Hz.


**Collapsed pill on Search (2026-11-06).** `GlassBottomBar` faded every tab icon to 0 when `isSearchSelected` (no tab is "active" on Search), so scrolling down in Search collapsed the pill to an empty circle. Now the pill collapses onto **Home** instead — `selected` resolves to tab 0 while searching (`isSelected` simplified accordingly), so the dead pill always shows a working home button. Tests: `test/glass_bottom_bar_test.dart` (collapsed-on-Search shows Home; tab collapse unchanged).

## 4. Latest on-device self-test (2026-11-05, OnePlus)

Build: debug arm64, `--dart-define=START_ROUTE=/sports --dart-define=P2P_SELFTEST=true --dart-define=LOG_TO_FILE=true`; logs via `run-as com.tmovies.flutter cat app_flutter/tmovies.log` (logcat empty on these devices, §8).

```
P2P SELFTEST start: url=http://ts77.3xstm2.one/super/3x_892702.m3u8 token=wMbDNH14R announce=https://vip1.openaocommunities.top/v1 signal=wss://sg1.openaocommunities.top
p2p: engine started (token wMbD…, announce https://vip1.openaocommunities.top/v1, signal wss://sg1.openaocommunities.top)
P2P SELFTEST engine=true
P2P SELFTEST local=http://127.0.0.1:39243/super/3x_892702.m3u8
P2P SELFTEST request1 400 85ms body=304B excerpt=<!DOCTYPE HTML ...><title>403 Forbidden</title>...<p>denied by Referer ACL</p><hr/>Powered by Tengine ... CDN Request Id: a3b512a817938644713434084e</body>
P2P SELFTEST t=3s..24s connected=false peers=0 p2p=0 cdn=0
```

Same run, real `/hedy/` attempt: `pass1`/`pass2` `sx_924491` → `not connected after 6000ms` → `sports: p2p could not proxy the feed, playing direct`.

Earlier mux-fixture run (pre-`videoId` fix, for reference): playlist `200`, hop0 `200`, hop1 `200` with `0B`, `connected=false peers=0` throughout.

Interpretation: proxy + signalling work; peers never materialise; CDN visibly refuses with `403 Forbidden (denied by Referer ACL, Tengine)` on the raw `/super/` path through the proxy — so header/Referer parity is a live suspect alongside token identity. The raw-`/super/` self-test 403 is expected form; the excerpt makes header fixes directly observable.

## 5. `/super/` feeds — SOLVED (2026-10-25, unchanged)

RBTV+ never requests the raw URL: signs it, sends to a rotating Cloudflare front; segments come from a per-segment front in the playlist. Full proof: `docs/RBLIVE_SPORTS_PLAN.md` §12.9.

1. `rb-session` response header on `/api/stream/detail` (decrypted: `<uuid>-<client-ip>-<epoch>asid<id>` — mint on device, now).
2. `token = Base64(AES-256-CTR(key, iv, rbSession)) + 'a'` → `lib/services/sports/rblive_sign.dart` (`test/rblive_sign_test.dart`, 6).
3. Playlist `https://<front>/token-<token>/cfall/s2001/v3b/<blob>/super/3x_<id>.m3u8` — verified `200 + #EXTM3U`.
4. CSL `_ctump/_ctuph/_ctutt` → `bruDecode` → segment host/path/timeout → `lib/services/sports/rblive_csl.dart` (`test/rblive_csl_test.dart`, 3).
5. Segments with `p2pConfigV3.basicConfig.rbHeaders` (from `/api/common/params`, ROT47 JSON) as Referer/Origin → `200 video/mp2t`.

Proxy built/verified on device: `lib/services/sports/rblive_proxy.dart`, wired into `SportsPlayerScreen` (ahead of P2P) and `RbLiveService._probe`, tests `test/rblive_proxy_test.dart` (3), self-test `--dart-define=RB_SUPER_SELFTEST=true`:

```
RB SELFTEST probe=PLAYABLE
RB SELFTEST localPlaylist=200 … bytes=394
RB SELFTEST localSegment=200 type=video/mp2t bytes=517940
RB SELFTEST *** MEDIA OK ***
```

Pitfalls: send `rb-session` as a header too; keep `autoUncompress` on for the playlist fetch (off → gzipped body, never matches `#EXTM3U`). Root unlocked this (KernelSU-Next).

## 6. P2P plumbing (reference)

| Piece | File |
|---|---|
| Policy `direct`/`p2p`/`blocked` | `lib/data/p2p/p2p_decision.dart`, `test/p2p_decision_test.dart` |
| Engine wrapper (token, headers, `genChannelIdFromM3u8`, parse incl. `videoId`, stop, stats) | `lib/data/p2p/p2p_engine_service.dart`, `test/p2p_engine_service_test.dart` |
| On-device self-test | `lib/dev/p2p_selftest.dart` |
| Settings toggle + ack + Wi-Fi-only | `core/play_sources.dart`, `core/settings_service.dart`, `features/settings/settings_screen.dart` |
| Sheet P2P badge / tap gate | `features/sports/stream_sheet.dart` |
| Player: start → `parseStreamURL` → play `127.0.0.1`, watchdog, stats chip, stop on dispose | `features/sports/sports_player_screen.dart` |
| Provider | `features/sports/sports_controller.dart` (`p2pEngineProvider`) |
| Vendored plugin | `packages/flutter_p2p_engine/` |

User decisions: RB's token, sports only, default off, engine killed on leaving. Build fixes (do not undo): `build.gradle` — removed `maven { url "file://$localMavenPath" }`, `compileSdkVersion 33 → 36`, `minSdkVersion 17 → 21`; `AndroidManifest.xml` added `ACCESS_WIFI_STATE` (engine polls `WifiManager.getConnectionInfo()`; without it the process dies with a SecurityException on a background thread).

Server config (`common:p2p:v3`, from RBTV+): token [REDACTED — recover from `handoffp2p.md` §3 or `p2p_engine_service.dart`], announce `https://vip1.openaocommunities.top/v1`, signals `wss://sg1.openaocommunities.top`, `wss://sg1.openaocommunities.sbs`, `wss://sg.meshify.cloud`, `iframePlayerDomains` randomised per play into Referer/Origin, `basicConfig.rbHeaders` (403 `NAR` without them).

## 7. Historical build & test status (2026-11-05)

For the current playback/download build see §0.

- **Tests:** `flutter test` → **537 passed, 2 skipped, 0 failed** (was 532; +5: `rblive_params_test` 2, `p2p_engine_service_test` +3 net). `test/p2p_engine_service_test.dart` → 15 passed.
- **Analyze:** touched files → 0 errors (pre-existing infos only).
- **APKs:** `build/app/outputs/flutter-apk/app-debug.apk` (176,045,877 B, 2026-11-05 evening, arm64, P2P + `P2P_SELFTEST`/`LOG_TO_FILE`); `build/app/outputs/apk/release/app-release.apk` (**62,978,987 B, 2026-11-06 ~17:52, current tree incl. web-player embed + banner shield**; device-verified: installs, launches, live `/hedy/` basketball plays in-app with top banners removed).
- **Devices:** OnePlus `3B15CQ0147B00000` (CPH2747, OP611FL1, Android 17/SDK 37, TLS adb — offline at last check); Realme `1ef0c21b0013` (RMX3888, Android 16, USB — used this session, root via KernelSU works: `su -c 'ss -tunap'` attributes sockets per process).
- **No git repo** in the project dir. Pre-edit backup of the touched files: `/tmp/backup_handoff_20261105/` (PC-local, may not survive).

## 8. Device/verification quirks (read before testing)

- **logcat returns 0 lines** on these devices (`logcat -d`, `-b main`, `--pid=` all empty even for a running process; `/dev/log` empty, `/dev/logfs` denied). Use `--dart-define=LOG_TO_FILE=true` + `run-as com.tmovies.flutter cat app_flutter/tmovies.log`.
- **adb serials:** OnePlus appears as TLS URI `adb-3B15CQ0147B00000-G2BkSr._adb-tls-connect._tcp.` (trailing dot required); bare `3B15CQ0147B00000` is rejected. Re-check `adb devices -l` before every install.
- **Activity:** real name is `com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity`; use `monkey -p com.tmovies.flutter -c android.intent.category.LAUNCHER 1`.
- **RBTV+** loads ads on home — never idle in it; `am force-stop` when done.
- **Enable P2P without the UI** (debug, debuggable): set `flutter.p2p_enabled`, `flutter.p2p_warning_acknowledged`, `flutter.p2p_wifi_only` in `shared_prefs/FlutterSharedPreferences.xml` via `run-as`.
- **Commands:**
  ```bash
  cd /c/Users/user/Downloads/mobiesforapp/tmovies_flutter
  /c/src/flutter/bin/flutter analyze lib/data/p2p/p2p_engine_service.dart lib/dev/p2p_selftest.dart
  /c/src/flutter/bin/flutter test test/p2p_engine_service_test.dart
  /c/src/flutter/bin/flutter build apk --debug --target-platform android-arm64 \
      --dart-define=START_ROUTE=/sports --dart-define=P2P_SELFTEST=true --dart-define=LOG_TO_FILE=true
  "$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe" -s "adb-3B15CQ0147B00000-G2BkSr._adb-tls-connect._tcp." install -r build/app/outputs/flutter-apk/app-debug.apk
  ```
  Overrides: `--dart-define=P2P_TOKEN=…`, `--dart-define=P2P_SIGNAL='{"AS":[…]}'`.

## 9. Next steps, in order

1. **~~applicationId test (§3.3 experiment 1)~~ DONE — negative.** Package name and label tests both still 0 peers; RBTV+ control plays the same feed class with tracker+signal connected (§3.3 results). Remaining binding: signing-cert SHA-1 — unreplicable. Do not re-run these tests.
2. **Unseal `f100`** (the `/api/stream/detail` binary credential, AES-256-CBC with STK/STI from `AppEnvParams`) — now the **only** remaining route to `/hedy/` playback in this app.
   **DONE (2026-11-05 night) — negative with evidence.** Live `/hedy/` `sx_925960`: f100 (64 B) decrypts cleanly (STK/STI base64-decoded → AES-192-CBC, manual PKCS7 strip) to a `PBDataStreamOriginalInfo` containing **only field 4 (the same URL)** — `fields=[4]`, headersMap (20) absent/empty, extra (21) absent. Segment fetch with those (empty) headers still 401. f100 carries no segment credential for `/hedy/` feeds (the `viaInjectOriginal`/STINJ path it feeds is for the `/v3b/` family). Remaining options: MitM capture of RBTV+ (confirm the tracker's rejection reason + exact segment headers — heavy rig work) or accept `/hedy/` as RBTV+-only and ship (release rebuild).
3. **Init-once semantics.** RBTV+ inits at app start and keeps running; this app inits per play, stops on dispose. The self-test already inits at launch and still got 0 peers, so init timing is probably not the blocker — only revisit if (2) points elsewhere.
4. **Release APK — DONE (rebuilt 2026-11-06 with the web-embed).** `/hedy/` P2P feeds play via the web player; `/super/` + direct feeds unchanged.
5. **Live TV §30 is separate.** Three fixes (three-dots, fit/fill, MPG) NOT STARTED as of 2026-11-01; independent of P2P.

## 10. Tool-layer caveat

Tool output was intermittently corrupted in earlier sessions: `patch` success with `files_modified: [">"]` while unchanged; `read_file` duplicated line numbers; `execute_code` dropped large stdout; parallel `grep` counts cross-wired; long sed/grep loops produced hundreds of `[Duplicate tool output]`. Verification that survived: one small integer per call, and `write_file` with `verified: true`. Lost specifics recoverable via `session_search(session_id='20261105_112154_44d011')`. Stale: `test/iptv/live_url_candidates_test.dart`, `test/livetv/live_url_candidates_test.dart`, `lib.bak.<epoch>/`.

---

## 11. Older sessions (condensed — full history recoverable from session history)

Resume rounds 2–3 (embed auto-play, dialog race, `lib/core/resume_guard.dart`) §9–10; torrent source (TorrServer, five indexers) §8; VidZee → native §17 (later menu fix §19 — scrapers must run unconditionally, menu routes through gates, `PLAYER_SOURCE=Auto` for menu verification); PlayTorrio/VidAPI/CloudStream interception rig (§§18–24: per-host DNS/iptables/Frida rig, CA bind mount, DROP/attribution bisection → `streamdata.vaplayer.ru` → `VidApiScraper` with `needsImdb`); Android TV port §25 (`tv_port.md`); StreamFree direct HLS §26; auto-update + web portal §27; TV orientation fix §28; Live TV §30 (extension-fallback code in tree — decide keep/revert; three real fixes NOT STARTED, see §9.6 above).
