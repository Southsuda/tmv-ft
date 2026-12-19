# RB Live P2P playback — design plan

Status: **plan only, nothing implemented.** Written after proving on the user's phone that the original
`com.rblive.app` plays these exact feeds while our app cannot (§1).

---

## 1. What was proven before planning

| Fact | Evidence |
| --- | --- |
| The original app plays a feed we cannot | Córdoba vs Eibar, LALIGA Hypermotion, 90'+5, feed `Movistar2`, live video on screen |
| It never fetches those segments over HTTP | 7 TCP sockets for uid 10057 while playing: their API, DNS (8.8.8.8/1.1.1.1/9.9.9.9), two others — **none** to `*stm2.*` |
| Media travels over UDP/WebRTC | 3 UDP sockets: two unconnected (ICE), one connected flow; `libdatachannel_wrapper.so` loaded at launch |
| The engine is a known SDK | decompiled classes `com.p2pengine.core.{p2p,hls,dash}`, `com.p2pengine.sdk.P2pEngine`, `DataChannel`, `PeerChannel` — this is **SwarmCloud / Cdnbye HLS-P2P Engine** |
| Our direct HTTP path is dead | `/hedy/…` manifests 200, segments **401 nginx Basic**; `/super/…` manifests 403; identical on fibre and mobile data; every header/credential the APK exposes was tried (`docs/RBLIVE_SPORTS_PLAN.md` §12) |

So the only known way these feeds play is: **segments arrive from a P2P swarm, not from the CDN.**

---

## 2. The engine we would use

`flutter_p2p_engine` **1.3.0** — official SwarmCloud Flutter SDK (publisher `cdnbye.com`, MIT wrapper),
same engine family as the APK, Android/iOS/macOS.

API that matters (read from the package source, not the docs):

```dart
FlutterP2pEngine.init(token, config: P2pConfig(...), infoListener: (Map m) {…});
await FlutterP2pEngine.setHttpHeadersForHls({'User-Agent': …, 'Origin': …, 'Referer': …, 'rb-session': …});
final localUrl = await FlutterP2pEngine.parseStreamURL(sourceUrl);
await FlutterP2pEngine.stopP2p();
```

Key properties:

* It is an **HTTP proxy**: `parseStreamURL` returns `http://127.0.0.1:<port>/…`, so **any** player works —
  ours included (`PlayerSurface`/media_kit needs no change beyond the URL).
* `setHttpHeadersForHls` makes the engine fetch the CDN with *our* headers — required here
  (UA + Origin + rotating referer + `rb-session`).
* `P2pConfig` exposes `announce`, `signalConfig`, `trackerZone`, `wifiOnly`, `diskCacheLimit`,
  `maxPeerConnections`, `sharePlaylist`, `geoIpPreflight` — all of which the APK also configures
  (`common:p2p:v3`, `common:p2pconfig.playerConfigV2`).
* Documented limits: **one stream at a time**, no LL-HLS (our feeds are plain HLS — fine).
* Android needs `maven { url 'https://maven.swarmcloud.net/repository/maven-releases/' }` — one line in
  `android/build.gradle.kts`.

---

## 3. The blocker that decides the whole thing: whose swarm?

A P2P engine is only as good as the peers in **its token's swarm**. This is the crux:

| Token | Swarm | Result for our feeds |
| --- | --- | --- |
| **RB's own** (`wMbDNH14R`, in the APK, announce `vip1.openaocommunities.*`) | thousands of RB users already watching that channel | segments come from peers → **plays**, exactly like their app |
| **Our own** (free token from `dash.swarmcloud.net`) | our own users only; on day one, one peer (us) | the engine must fetch from the CDN itself → **401** → still nothing |

That is not a detail, it is the whole feature. Using RB's token means:

* our traffic joins **their** swarm, consuming **their** quota and their CDN's egress;
* their token can be rotated at any release, breaking us silently;
* it is using someone else's credential — the same objection as shipping their API keys.

An own token only becomes useful once our app can fetch the media itself (unsolved 401), or once enough
of our users watch the same channel at the same time — and even then the first peer still needs a working
CDN fetch, which we do not have.

**This needs an explicit decision before any code is written.** Options are in §8.

---

## 4. Integration shape (independent of the token decision)

```
lib/data/p2p/p2p_engine_service.dart     wrapper: init / headers / parseStreamURL / stop + state
lib/data/p2p/p2p_config.dart             token + P2pConfig from settings & RB params
lib/features/sports/stream_sheet.dart    play-mode badge per feed (direct / p2p / blocked)
lib/features/sports/sports_player_screen.dart  play via local URL when P2P is on
lib/core/play_sources.dart + settings    p2p_enabled, p2p_wifi_only, p2p_notice_acknowledged
```

### 4.1 Lifecycle

* Init **lazily on first sports playback** (not at app start) with `P2pConfig(logLevel: info,
  announce/signal from config, trackerZone: HongKong, sharePlaylist: false)`.
* One engine, one stream: `stopP2p()` when leaving the player — mirrors how the torrent engine is stopped
  on dispose in this app.
* `infoListener` → a stats chip in the player: `P2P 4 peers · 62 % · 1.2 MB/s` (same pattern as the
  torrent `17.8 MB/s · 25P` chip).

### 4.2 Play path

1. Resolve feeds exactly as today (`RbLiveService.resolveStreams`).
2. Probe the manifest (unchanged). **Segment 401 stops being fatal**: with P2P enabled, such a feed is
   marked `p2p` ("via peers") instead of `blocked`.
3. On pick: `setHttpHeadersForHls(playHeaders(session))` → `parseStreamURL(url)` → `PlayerSurface.open(local)`.
4. First-frame watchdog: if no frame in 12 s → `stopP2p()` and retry the raw URL once → then surface the
   real error. Never leave the user on a spinner (the lesson from §11.2 of the sports plan).

### 4.3 Settings (opt-in, like the torrent source)

* `P2P playback` toggle, default **off**.
* First run shows a notice that must be acknowledged: *streams are shared with other viewers, uploading
  uses your data and battery; only while the player is open.*
* `Wi-Fi only` sub-option → `P2pConfig(wifiOnly: true)`.
* Nothing runs when the toggle is off; the app stays HTTP-only and honest.

---

## 5. What gets measured (so this is provable, not hopeful)

| Metric | Source | Target |
| --- | --- | --- |
| First frame time (P2P vs direct vs their app) | our logs + stopwatch | within ~2 s of their app |
| Peers connected | `infoListener` | > 0 within 10 s for a live match |
| P2P ratio | `infoListener` | > 40 % after 60 s, else the swarm is dead for that channel |
| Data down / up | `infoListener` | down not worse than direct; up reported to the user |
| Failure ladder | logs | 401 → p2p → raw → error, with the exact rung in the message |

A/B on the phone: same match, their app vs ours, side by side, screenshots + logcat.

---

## 6. Tests

* `test/p2p_engine_service_test.dart` — fake platform channel: init once, headers set before parse,
  parse failure falls back to the raw URL, stop clears state, second stream refused while one is live
  (SDK limit).
* `test/stream_sheet_test.dart` — extends the existing 4 tests with the `p2p` badge state.
* Unit-tested pure function `p2pDecision(feed, engineReady, preferP2p)` → `direct | p2p | blocked`, so
  the policy is not buried in widgets (same approach as `resume_guard.dart`).

---

## 7. Risks

1. **Token** — the item in §3. Without an answer this plan cannot proceed past a stub.
2. **Swarm availability** — even with RB's token, a channel with few viewers has no peers; the engine
   then falls back to CDN and 401s.
3. **SDK updates** — SwarmCloud ships new versions; their token/API can change. The wrapper must fail soft.
4. **Battery/data** — an always-on P2P engine uploading in the background is unacceptable; hence
   init-on-play, stop-on-exit, `wifiOnly` option.
5. **Legal** — this is the same piracy question as the streams themselves, one layer deeper: it also makes
   the user an uploader. That belongs in the acknowledgement text, plainly.
6. **APK size** — the engine adds a few MB of native libs (WebRTC-based); acceptable next to the 64 MB
   torrent engine already bundled.

---

## 8. Decisions needed

1. **Token**: (a) ship RB's token `wMbDNH14R` for a personal build and accept that it is their credential
   and their quota; (b) register our own free token and accept that playback stays broken until the app
   can fetch media itself; (c) don't ship P2P at all and keep RB Live list-only.
   *My recommendation: (c) for the shipped app, (a) only as a local experiment you explicitly accept.*
2. **Scope**: sports feeds only, or also the movie/TV scrapers (where the CDN works fine and P2P would
   only add bandwidth-sharing risk)?
   *Recommendation: sports only.*
3. **Default state**: off (recommended) or on with a first-run notice?
4. **Stop policy**: stop the engine when leaving the player (recommended, matches the torrent engine) or
   keep it warm for the session?

---

## 9. Build order once decided

| # | Step | Done when |
| --- | --- | --- |
| 1 | `p2pDecision()` + tests | pure policy, no SDK |
| 2 | Add `flutter_p2p_engine`, maven repo, settings + notice | app builds, toggle persists, engine off |
| 3 | `P2pEngineService` + fake-channel tests | init/headers/parse/stop unit-tested |
| 4 | Wire the sports player, stats chip, failure ladder | a live match plays through `127.0.0.1` on device |
| 5 | A/B vs their app on the same match | first-frame and peer count recorded |
| 6 | Update `docs/RBLIVE_SPORTS_PLAN.md`, `handoff.md`, the skill | plan documents what shipped |

---

## 10. Implementation (2026-10-24, late) — built, not yet device-verified

Decisions taken by the user: **RB's token**, **sports only**, **default off**, **kill on leave**.

### What exists now

| Piece | File |
| --- | --- |
| Pure policy (`direct` / `p2p` / `blocked`) + tests | `lib/data/p2p/p2p_decision.dart`, `test/p2p_decision_test.dart` |
| Engine wrapper (token, headers, parse, stop, stats) + fake-adapter tests | `lib/data/p2p/p2p_engine_service.dart`, `test/p2p_engine_service_test.dart` |
| Settings: toggle + acknowledgement dialog + Wi-Fi-only | `core/play_sources.dart`, `core/settings_service.dart`, `features/settings/settings_screen.dart` |
| Sheet badges (`P2P` chip, "via peers" subtitle, tappable when P2P is on) | `features/sports/stream_sheet.dart` |
| Player: start → `parseStreamURL` → play `127.0.0.1`, 14 s watchdog, stats chip, stop on dispose | `features/sports/sports_player_screen.dart` |
| Provider (one engine, disposed with the scope) | `features/sports/sports_controller.dart` (`p2pEngineProvider`) |

Token is `String.fromEnvironment('P2P_TOKEN', defaultValue: 'wMbDNH14R')`, so
`--dart-define=P2P_TOKEN=…` overrides it without touching code. Announce defaults to the
`swarmcloud-app` AppTracker host from `common:p2p:v3`.

### Two build fixes the vendored package needed

1. `android/build.gradle` builds `file://$localMavenPath` from a Windows path →
   `:app:mergeDebugAssets` fails with *"Cannot convert URI … to a file"*. The local repo is empty
   upstream (artifacts come from `maven.swarmcloud.net`), so the line was removed.
2. `compileSdkVersion 33` + its own androidx deps → AGP refuses (needs 34+). Bumped to **36**,
   `minSdkVersion 17` → **21**.

Hence `packages/flutter_p2p_engine/` (vendored, `path:` dependency). Only those two lines differ.

### State

- `flutter analyze lib`: 0 errors.
- Tests: **405 passing, 2 failing** — the same external PlayTorrio ones, unrelated.
- Debug APK with the engine builds (156 MB debug, arm64).
- **Device verification outstanding**: the phone left adb (`adb devices` empty) right at install time.

### What the device run must show

```
p2p: engine started (token wMbD…, announce https://vip1.openaocommunities.top/v1)
p2p: http://play.10xstm2.top/hedy/sx_… -> http://127.0.0.1:<port>/…
sports: p2p produced no frames in 14s …        (only if the swarm is empty)
p2p: engine stopped                              (on leaving the player)
```
plus the `P2P n peers · x%` chip, and video where the sheet shows the `P2P` badge.

---

## 11. Device results (2026-10-24, 23:0x) — engine works, swarm does not

Implemented as decided and run on the OnePlus. Four things were proven, one was not.

**Proven**

| Step | Evidence (logcat, `I flutter`) |
| --- | --- |
| Engine starts with RB's token | `p2p: engine started (token wMbD…, announce https://vip1.openaocommunities.top/v1, signals AS)` |
| Local proxy rewrite | `p2p: http://play.0xstm2.top/hedy/sx_887512/index.m3u8 -> http://127.0.0.1:35855/hedy/sx_887512/index.m3u8` |
| Player consumes the proxy | `native player open: http://127.0.0.1:35855/hedy/sx_887512/index.m3u8` |
| Watchdog + kill policy | `p2p produced no frames in 30s (peers 0), falling back to the CDN` → `p2p: engine stopped` |
| Sheet policy | `DZ PT — Portuguese · via peers [P2P]` tappable; `AI TH — host refused (403)` greyed |

**Crash found and fixed:** the engine polls `WifiManager.getConnectionInfo()` on its own timer;
without `ACCESS_WIFI_STATE` (a *normal* permission, no prompt) that throws `SecurityException` on a
background thread and kills the process. Their APK declares it; ours did not. Added to the manifest.

**Not proven — no peers.** Four channels (Thai boxing, women's Serie A, Spanish regional, Portuguese),
30 s each, `peers 0` every time, and the SDK's info listener never fired once. The engine did contact
their hosts (DNS for `vip1.openaocommunities.top`, `stun.swarmcloud.org`, plus the AS signals after
`signalConfig` was wired), so it is reaching the tracker — it just never becomes a member of a swarm.

**Interpretation.** A SwarmCloud token is issued per registered app; the tracker/signal pair most likely
binds membership to that app identity, not to the token string alone. RB's token therefore authenticates
the *announce* but does not put us in their swarm. The alternative (the channels simply had no viewers)
cannot be excluded from four samples, but `peers 0` on a Portuguese league match at peak hour makes it
unlikely to be the whole story.

**Consequence.** The feature is safe but ineffective: it delays 30 s, then falls back to the direct URL
which is 401. Settings now says so plainly ("Experimental … has not yet found peers"). Options:

1. Keep it off-by-default and documented (current state) — costs nothing when off.
2. Remove the dependency and the code; keep this document as the record.
3. Continue the reverse-engineering: recover the SDK's channel identity (`announce + "/channel"` request
   shape, `com.p2pengine.core.tracking.j`) and check whether the tracker reports peers for a channel RB
   is actively serving. If it does, the gap is client-side config; if it does not, their playback is not
   coming from the swarm at all and this whole path is a dead end.
