# Handoff — P2P (RB Live / SwarmCloud)

**Purpose:** everything known about why P2P works in RBTV+ (`com.rblive.app` 3.0.323) and not in this app, with exact files, logs, and the next experiment. Read §1, §6, and §13 first.

Sources: `docs/RBLIVE_P2P_PLAN.md`, `docs/RBLIVE_SPORTS_PLAN.md` §11–§13, `handoff.md` §11–§13, `p2p_knowledge.md`, decompiled APK at `tool/rb_apk/com.rblive.apk` (jadx output at `tool/rb_out/sources/`).

---

## 1. TL;DR

- RBTV+ plays these feeds **only over WebRTC datachannels from other viewers**, never HTTP to the CDN. `libdatachannel_wrapper.so` + SwarmCloud/Cdnbye (`com.p2pengine.sdk.P2pEngine`).
- This app ships the same native engine (`flutter_p2p_engine`) behind a local HTTP proxy (`127.0.0.1`). **Proxy works, signalling works, we get 0 peers.**
- The open question is **why no peer ever materialises.** Current best theory: the swarm key (`videoId`) we pass is wrong (`null` → wrong content ID) or the token is bound to RB's package identity. Both are cheap to test with the phone + jadx.

| | RBTV+ (works) | This app (0 peers) |
|---|---|---|
| Engine | SwarmCloud native, in-process | Same `p2pengine` AAR via `flutter_p2p_engine` |
| Producer | `P2pEngine.init(token, P2pConfig…)` at **app start**, init-once | `FlutterP2pEngine.init(...)` **per play** |
| URL in | `parseStreamUrl(url, videoId)` where `videoId = UrlTools.genChannelIdFromM3u8(url)` | `parseStreamUrl(url)` with **`videoId = null`** |
| Ignore headers | no | ignored until set |
| `localUrlFor()` | parse → play loopback directly | parse → 10 s `isConnected()` poll → null on timeout so player falls back to direct |
| Stats | `P2pUtils` PiP overlay (`ppSegmentUrl`, peers, p2pDownloaded/Uploaded) | 1 Hz chip `P2pStats` (`peers`, `p2pBytes`, `cdnBytes`, `speedBps`) |
| On exit | engine keeps running for the process | `stopP2p()` on dispose |

## 2. The two URL families

| Family | Example | Direct HTTP result | What plays it |
|---|---|---|---|
| `http://play.10xstm2.top/hedy/sx_<feedId>/index.m3u8` | FC Osaka vs Roasso Kumamoto `919921` | Playlist `200 #EXTM3U`; segments `401 WWW-Authenticate: Basic` (nginx) | **Swarm only** |
| `http://ts77.3xstm2.one/super/3x_<feedId>.m3u8` | Bengaluru B vs Bangalore Dream United `922146` | `403` raw (geo/IP Tengine ACL) | Signed `/super/` proxy (built) **and** swarm |

The `/super/` path is **solved** without P2P (§13 handoff): `rblive_sign.dart` (`AES-256-CTR`, key `a7981cc9eb2f4d19dcfea57b101ecd89`, IV `8017d3a8f1400d2f`), `rblive_proxy.dart` (Cloudflare front + CSL), `rblive_csl.dart`. It does **not** close the 401 on `/hedy/`. That family is the whole ballgame.

The credential that would close it — field `f100` in `/api/stream/detail` (params cipher) — is still unsealed. Until it is, HTTP alone cannot play these.

## 3. How RBTV+ does it (device-proven)

While RBTV+ plays Córdoba vs Eibar, LALIGA Hypermotion, feed `Movistar2`, 90'+5 (live video on screen):

- **7 TCP sockets for uid 10057**: their API, DNS (8.8.8.8 / 1.1.1.1 / 9.9.9.9), two others — **none to `*stm2.*`**.
- **3 UDP sockets**: two unconnected (ICE), one connected flow.
- **`libdatachannel_wrapper.so` loaded** at launch.
- **No HTTP segment fetches to the CDN at all.**

`com.p2pengine.core.{p2p,hls,dash}`, `com.p2pengine.sdk.P2pEngine`, `DataChannel`, `PeerChannel` — SwarmCloud/Cdnbye HLS-P2P Engine.

### Server config that matters (`common:p2p:v3`)

| Key | Value (AS) | Notes |
|---|---|---|
| `token` | `wMbDNH14R` | swarm identity — **this one line decides everything** |
| `announce` (`AppTracker`) | `https://vip1.openaocommunities.top/v1` | |
| `signals` | `wss://sg1.openaocommunities.top`, `wss://sg1.openaocommunities.sbs`, `wss://sg.meshify.cloud` | regional; engine takes **one wss at a time** |
| `iframePlayerDomains` | `mimi01eo.fut0newsiryroquite.cfd`, `tim01bp.2wc4tool8utphnumber.cfd`, `morgan01cf.8l3duspoken587uclock.cfd` | randomised per play into `Referer`/`Origin` by `HlsInjectManager.getPlayerHeadersByIframe` |
| `basicConfig` | — | `rbHeaders` Referer/Origin; segments 403 (`NAR`) without them |

Decompiled names to grep when you re-read the APK: `PPManager`, `PPNetInterceptor`, `P2pUtils`, `HlsInjectManager`, `UrlTools`, `RBCrypto`.

### What `genChannelIdFromM3u8` does

`com.rblive/common/utils/UrlTools.java:54` — jadx-decompiled (classes2.dex):

```java
public final String genChannelIdFromM3u8(String str) {
    // takes the m3u8 URL, strips host + extension, returns a channel-id hash segment
}
```

`PPManager.java:445-447, 689`:

```java
private final String genChannelId(String str) {
    String strGenChannelIdFromM3u8 = UrlTools.INSTANCE.genChannelIdFromM3u8(str);
    LogUtils.d(TAG, "parseStreamUrl url channelId: " + strGenChannelIdFromM3u8);
    ...
}
liveResource.setPipUrl(
    companion3 != null
      ? P2pEngine.parseStreamUrl$default(companion3, str, genChannelId(str), null, 4, null)
      : null
);
```

**RBTV always passes a derived `videoId`. We pass `null`.** The plugin forwards it: `P2pEngine.instance?.parseStreamUrl(url)` vs `engine.parseStreamUrl(url, videoId)` (`MethodHandler.kt:305-317`). If the swarm keys content by that id, null announces a different content ID and **no peer has it**.

## 4. The chain from URL → video

Fresh decode today (2026-11-04, football `sportType=1`, `language=0`), all live:

| Match | Feed | `decodeStreamUrl(cipher)` (pass this to `parseStreamUrl`) | Playlist | Segment |
|---|---|---|---|---|
| FC Osaka vs Roasso Kumamoto | 919921 `TyR` site 2001 | `http://play.10xstm2.top/hedy/sx_919921/index.m3u8` | 200 (524 B) `#EXTM3U` `#EXT-X-MEDIA-SEQUENCE:1245` | **401** `Authorization Required` (179 B), even with `Range: bytes=0-1` |
| Bengaluru B vs Bangalore Dream United FC | 922146 `YT` site 2001 | `http://ts77.3xstm2.one/super/3x_922146.m3u8` | 403 raw (signed path only) | — |
| Dalian Football School Women vs Shandong Jinghua Women B | 919622 `TyR` site 2001 | `http://play.10xstm2.top/hedy/sx_919622/index.m3u8` | 200 (523 B) | **401** |

Live list right now: 170 matches, 5 started-with-feeds (plus 4517731/4517732).

## 5. What is in this tree

| Piece | File |
|---|---|
| Pure policy `direct`/`p2p`/`blocked` (+6 tests) | `lib/data/p2p/p2p_decision.dart`, `test/p2p_decision_test.dart` |
| Engine wrapper (token, headers, parse, stop, stats) (+7 tests) | `lib/data/p2p/p2p_engine_service.dart`, `test/p2p_engine_service_test.dart` |
| Settings: toggle + ack + Wi-Fi-only | `lib/core/play_sources.dart`, `lib/core/settings_service.dart`, `lib/features/settings/settings_screen.dart` |
| Badge / gate in sheet | `lib/features/sports/stream_sheet.dart` |
| Player: `parseStreamURL` → play `127.0.0.1`, 30 s watchdog, stats chip, stop on dispose | `lib/features/sports/sports_player_screen.dart` |
| Provider | `lib/features/sports/sports_controller.dart` (`p2pEngineProvider`) |
| Vendored plugin (2 lines changed) | `packages/flutter_p2p_engine/` |
| Docs | `docs/RBLIVE_P2P_PLAN.md`, `docs/RBLIVE_SPORTS_PLAN.md` §11–§13, `p2p_knowledge.md` |
| Decompiled RBTV | `tool/rb_out/sources/` (`com/p2pengine/sdk/P2pEngine.java`, `com/rblive/common/manager/PPManager.java`, `com/rblive/common/utils/UrlTools.java`, `com/rblive/common/http/p2p/PPNetInterceptor.java`, `com/rblive/common/utils/P2pUtils.java`) |

Policy enum (`p2pDecision`):

- `playable` → `direct`
- `!playable` + enabled + HLS + note is `media needs auth (401)` / `host refused media (403)` / `host refuses this network (403)` → `p2p`
- otherwise (404, dead host) → `blocked`

## 6. The wrapper (`P2pEngineService`)

```dart
// lib/data/p2p/p2p_engine_service.dart
static const token = 'wMbDNH14R';  // RB's swarm token, --dart-define=P2P_TOKEN= to replace
static const announce = 'https://vip1.openaocommunities.top/v1';
static const signalConfig = 'wss://sg1.openaocommunities.top';  // one wss at a time

FlutterP2pEngine.init(token, config: P2pConfig(...));
FlutterP2pEngine.setHttpHeadersForHls(headers);
final localUrl = await FlutterP2pEngine.parseStreamURL(sourceUrl);  // no videoId today
await FlutterP2pEngine.stopP2p();
```

Gotchas:

- **`signalConfig` takes one wss URL, not a JSON blob.** `P2pConfig.Builder.signalConfig(main, backup)` → `signaling.h(main, backup)` (javap on `p2p_engine-3.14.0.jar`). Feeding the `common:p2p:v3` JSON silently fell back to `stun.swarmcloud.org` defaults and never announced. That's why ours now hardcodes `wss://sg1.openaocommunities.top` and `signalsConfig(List, List)` exists for more.
- **`isConnected()` is proxy-based** — `currentProxy != null && currentProxy.isConnected()` — and `currentProxy` is set only *inside* `parseStreamUrl()`. So `localUrlFor()` parses first, then polls 10 s, returns null if never connected. Waiting before parse can never succeed.
- **Init-once semantics** — RBTV starts it at process start (`P2pEngine.init` logs "Do not repeat initialization"). We init per play; a second init is a no-op and the first may race the network. The wrapper should start it from `main()` and let it idle.
- **`PlayerInteractor` / `onBufferedDuration`** may need `bufferedDurationGeneratorEnable` before the engine considers itself in playback.
- **Tracker join is lazy?** The self-test returns early when `isConnected()` is false, so the first request to the local proxy URL that could trigger the join is only made by the player (mpv). mpv's error came back in ~130 ms. Try: request the local URL unconditionally (even when the flag is false) and watch for the listener knock + real proxy status code.

## 7. Measured on device

```text
p2p: engine started (token wMbD…, announce https://vip1.openaocommunities.top/v1, signals AS)
p2p: http://play.10xstm2.top/hedy/sx_887512/index.m3u8 -> http://127.0.0.1:35855/hedy/sx_887512/index.m3u8
native player open: http://127.0.0.1:35855/hedy/sx_887512/index.m3u8
sports: p2p produced no frames in 30s (peers 0), falling back to the CDN   →   p2p: engine stopped
```

```text
p2p: engine started (… signal wss://sg1.openaocommunities.top)
p2p: http://ts77.3xstm2.one/super/3x_892702.m3u8 -> http://127.0.0.1:35639/super/3x_892702.m3u8
p2p: proxy connected=false after 10033ms
sports: p2p could not proxy the feed, playing direct
```

Two more self-test runs:

| URL | Proxy answer | `connected` | Peers |
|---|---|---|---|
| `…/hedy/sx_896117/index.m3u8` (stale) | `400`, 146 B nginx 404 | false 24 s | 0 |
| `https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8` | `200`, 752 B m3u8 ×2 (86–178 ms) | false 24 s | 0 |

**The proxy is a working HTTP proxy — it fetches from origin and hands the playlist back, including for non-RB playlists. The tracker/swarm half never connects.**

## 8. Why it still gets 0 peers

Ranked by plausibility:

1. **`videoId` is null (most likely).** RBTV: `PPManager` → `parseStreamUrl(url, genChannelIdFromM3u8(url))`. Us: `parseStreamUrl(url)` (no id). If the tracker keys on that id, null announces a different content.
2. **Package identity binding.** Token authenticated at announce, but swarm membership checked against `com.rblive.app` package / signature. No config tweak fixes this — you'd need to ship as `com.rblive.app` or own a registered token.
3. **Signalling cluster mismatch.** We feed one `wss://sg1.openaocommunities.top`. RBTV's `common:p2p:v3` has 3 (`sg1.top`, `sg1.sbs`, `sg.meshify.cloud`) and goes main+backup. If RBTV picks backup on failure, our single endpoint could be dead from this network while theirs works.
4. **Engine lifetime.** Init-on-play vs init-at-process-start race (see §6).
5. **Tracker join is lazy.** Join only fires on first local-proxy request, which our self-test skipped.
6. **No peers exist for small matches.** A Tuesday women's league may have <2 viewers at once. Classify on a top-tier fixture before concluding the engine is broken.

**Nothing in the wrapper proves the swarm itself was reached.** No `infoListener` event ever fired.

## 9. Build fixes (do not undo)

1. `packages/flutter_p2p_engine/android/build.gradle`: removed `maven { url "file://$localMavenPath" }` — produced `file://C:\…`, broke `:app:mergeDebugAssets`.
2. Same file: `compileSdkVersion 33 → 36`, `minSdkVersion 17 → 21` (its own androidx deps demand 34+).
3. `AndroidManifest.xml`: added **`ACCESS_WIFI_STATE`** — the engine polls `WifiManager.getConnectionInfo()`; without it the process died with SecurityException on the first P2P run.
4. `MethodHandler.kt`: guarded JNI crash with `Build.VERSION.SDK_INT >= 35` for Android 15+ / API 35–37 preview.

`libdatachannel_wrapper.so` ships (5,265,120 B, same as RBTV+'s). The APK pulled today: `tool/rb_apk/com.rblive.apk`, 15 MB, sha256 `2253083c3d8a8dc1f74a1d43e13cc0facfa9602cda1cd04f314c1f696e68f2c4`.

## 10. Settings

| Key | Default | Effect |
|---|---|---|
| `p2p_enabled` | off | Master toggle |
| `p2p_warning_acknowledged` | off | Enable stays disabled until "I understand, and it is my call" |
| `p2p_wifi_only` | on | Don't engage on mobile data |

CLI overrides: `--dart-define=P2P_TOKEN=…`, `--dart-define=P2P_ANNOUNCE=…`, `--dart-define=P2P_SIGNAL=…`.

## 11. Tests / build commands

```bash
cd /c/Users/user/Downloads/mobiesforapp/tmovies_flutter
/c/src/flutter/bin/flutter analyze lib                      # 0 errors
timeout 500 /c/src/flutter/bin/flutter test                 # ~425 pass, 2 external PlayTorrio fails
/c/src/flutter/bin/flutter build apk --debug --target-platform android-arm64 \
    --dart-define=START_ROUTE=/sports
"$ADB" -s 3B15CQ0147B00000 install -r build/app/outputs/flutter-apk/app-debug.apk
```

Enabling P2P without the UI (debug is debuggable):

```bash
"$ADB" shell run-as com.tmovies.flutter cat shared_prefs/FlutterSharedPreferences.xml
#   <boolean name="flutter.p2p_enabled" value="true" />
#   <boolean name="flutter.p2p_warning_acknowledged" value="true" />
#   <boolean name="flutter.p2p_wifi_only" value="false" />
"$ADB" push prefs.xml /data/local/tmp/prefs.xml
"$ADB" shell run-as com.tmovies.flutter sh -c 'cp /data/local/tmp/prefs.xml shared_prefs/FlutterSharedPreferences.xml'
```

## 12. Rooted phone evidence (Realme `1ef0c21b0013`, KernelSU `uid=0(root)`)

```
com.rblive.app 3.0.323 (versionCode 323, minSdk 21, targetSdk 34)
path: /data/app/~~mW3HifSeweJdlszJgnDeoQ==/com.rblive.app-pMiTsHmIE0RbcsOmmc_0ew==/base.apk
```

`NetworkHelper-REQ-CACHE/2a4ad178…` → `GET https://fhlsport550.tbak163cluk.xyz/cgi-trace` (200, `cf-cache-status HIT`).

`streamCache/78a97b9582c63dd0370f8f80316172e7.0`:

```
https://fhlsport550.tbak163cluk.xyz/token-IUIom7CWf…%2FjZC2ozqAfEjOk57WaHUFfDZQkqQtKXU0GRXzd3zVnmvx2e5BNVEEY%2F5MxTUm…/cfall/s2001/v3b/1n1q9oq5nUE0pQbiY3OfLKxhZGO4p3EgZv50o3N%3D/hedy/sx_917055/index.m3u8
```

`streamCache/*.1` (1 MB each) = cached media segments — proof the signed path fetched real TS. The token is the AES-256-CTR from `UrlTools.encodeStreamTokenA` (key `a7981cc9eb2f4d19dcfea57b101ecd89`, IV `8017d3a8f1400d2f`, "AES/CTR/NoPadding", UTF-8, Base64) over the `rb-session` header.

## 13. Next experiment (in order)

1. **Instrument the native engine directly.** Use the `P2P_SELFTEST` dart-define: start engine at launch, `parseStreamUrl` a known `/super/` URL, log `isConnected()` / `getPeerId()` / SDK log for 30 s. Request the local URL **unconditionally** (even when `isConnected()` is false) and watch for the listener knock + real proxy status code.
2. **Pass `videoId`.** First patch attempt: mirror `PPManager` — `genChannelIdFromM3u8(url)` → `parseStreamUrl(url, videoId)` — and call `setHttpHeadersForHls(calcRBHeaders equivalent)` *before* parse. This is the cheapest fix that matches the decompiled flow.
3. **Side-by-side differential on one match.** `tcpdump` + `ss -tunap` on the rooted phone: RBTV+ playing a `/hedy/` match vs our app. Log every DNS, wss, and UDP peer. That is the missing differential.
4. **Hold the token question separately.** Own token → empty swarm → CDN fetch → 401 → dead. RB token is a credential reuse (their quota, rotates silently). Pick in `docs/RBLIVE_P2P_PLAN.md` §8 and record it; don't drift.
5. **Validate on a top-tier match first.** Small leagues may have <2 viewers at once.

## 14. Decision matrix (pick one, record it)

| Option | What it means | When to pick it |
|---|---|---|
| 1. RB's token by default, README discloses | Working-in-theory P2P, risk of silent rotation | Personal build, you accept that |
| 2. Token behind `--dart-define`, default own | Empty swarm, doc says why | Public build, legal cleanliness over features |
| 3. Don't ship P2P, list+sheet only | Sports stays grey where it needs peers | Never — these feeds are product |
| 4. Solve the 401 without P2P | Unseal `f100` / find CDN credential | Only if someone delivers the params-cipher unseal |

## 15. Privacy / credibility

P2P means **upload**. The settings ack ("I understand, and it is my call") and the stats chip say so. Don't hide it. This is a personal build; shipping another app's SwarmCloud token is the same class as shipping their API keys.
