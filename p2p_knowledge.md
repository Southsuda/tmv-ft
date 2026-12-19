# P2P knowledge — how it really works

**Who this is for:** anyone who wants to understand (a) how `com.rblive.app` (RBTV+ / rbtv77) actually plays live sports feeds, (b) what was built in this Flutter port, and (c) why the port still doesn't get peers.

**TL;DR:** RBTV doesn't talk to the `*stm2.*` CDN over HTTP when playing. It runs a SwarmCloud (Cdnbye) HLS-P2P engine that fetches `.ts` segments over **WebRTC datachannels from other viewers**, then serves them to its local player over `127.0.0.1`. Our port ships the **same native engine** (`flutter_p2p_engine`) via a local HTTP proxy, but with **RB's stolen token** — and on device we connect (proxy + signalling work) yet **never see a peer**. That is the open problem.

`docs/RBLIVE_P2P_PLAN.md` is the original plan; `docs/RBLIVE_SPORTS_PLAN.md` §12 is the evidence log; `handoff.md` §11–§13 is the summary. <b>New live-probe results from the rooted Realme on 2026-11-04 are in §12 below.</b>

---

## 1. The two URL families (and which one needs P2P)

Every RB feed decodes (`decodeStreamUrl` = `rot47(s).substring(8)`, `lib/services/sports/rblive_crypto.dart`) to one of:

| Family | Example | What direct HTTP does | Who plays it |
|---|---|---|---|
| `http://play.10xstm2.top/hedy/sx_<feedId>/index.m3u8` | `FC Osaka vs Roasso Kumamoto` feed `919921` | Playlist `200 #EXTM3U`; segments `401 WWW-Authenticate: Basic` (nginx) | P2P swarm |
| `http://ts77.3xstm2.one/super/3x_<feedId>.m3u8` | `Bengaluru B vs Bangalore Dream United FC` feed `922146` | `403` raw to our requests; `100%` when signed | Signed `/super/` proxy **and** P2P |

The port's `p2pDecision` (`lib/data/p2p/p2p_decision.dart`) is pure policy on top of this:

- `playable` (segment probe answered) → `direct`
- `!playable` + P2P enabled + HLS + note is `media needs auth (401)` / `host refused media (403)` / `host refuses this network (403)` → `p2p`
- otherwise (404, dead host) → `blocked` (joining a swarm for a dead host just hides the truth)

The `/super/` family is mostly **solved without P2P** (§13 in handoff): `rblive_sign.dart` mints an AES-256-CTR token from the `rb-session` header, `rblive_proxy.dart` rewrites the playlist to a rotating Cloudflare front, and CSL decodes segment hosts. That closes the 403 — it does **not** close the 401 on `/hedy/`. The `/hedy/` family is the P2P case.

## 2. How RBTV+ plays it (proven on device)

### 2.1 What you see on the wire

While RBTV+ plays a feed (Córdoba vs Eibar, LALIGA Hypermotion, feed `Movistar2`, 90'+5, live video on screen):

- **7 TCP sockets for uid 10057**: their API hosts, DNS (8.8.8.8 / 1.1.1.1 / 9.9.9.9), two others — **none to `*stm2.*`**.
- **3 UDP sockets**: two unconnected (ICE), one connected flow.
- **`libdatachannel_wrapper.so` loaded** at launch — WebRTC datachannels (not media servers).
- No HTTP segment fetches to the CDN at all.

That pattern is the fingerprint of **SwarmCloud / Cdnbye HLS-P2P Engine**. Decompiled classes confirm it: `com.p2pengine.core.{p2p,hls,dash}`, `com.p2pengine.sdk.P2pEngine`, `DataChannel`, `PeerChannel`.

### 2.2 The RBTV config that matters

From the app's server-delivered `common:p2p:v3` (same block that carries `basicConfig`/`rbHeaders`):

| Key | Value (AS region) | Notes |
|---|---|---|
| `token` | `wMbDNH14R` | **The swarm identity.** Whose swarm you join. This one line decides everything. |
| `announce` (`AppTracker`) | `https://vip1.openaocommunities.top/v1` | Tracker/announce host |
| `signals` | `wss://sg1.openaocommunities.top`, `wss://sg1.openaocommunities.sbs`, `wss://sg.meshify.cloud` | Regional signalling – **one wss at a time** in `signalConfig(main, backup)` (see §6) |
| `iframePlayerDomains` | `mimi01eo.fut0newsiryroquite.cfd`, `tim01bp.2wc4tool8utphnumber.cfd`, `morgan01cf.8l3duspoken587uclock.cfd` | randomised per play into `Referer`/`Origin` via `HlsInjectManager.getPlayerHeadersByIframe` |
| `rbHeaders` | from `/api/common/params` (ROT47 JSON) | also the Referer/Origin the **segments** need (else `403 (NAR)`) |

`calcRBHeaders()` is the app's header factory. `UrlTools.signPlayUrl(playUrl, …)` is the second thing the APK does to a play URL before handing it to the player (jadx, classes2.dex). Both of these are live-server knobs, not bundle constants — the server can rotate them and break us silently.

### 2.3 The segment credential nobody has

`/api/stream/detail` returns an envelope whose binary fields carry the stream. Field `4` is the ROT47 cipher (decoded by our `decodeStreamUrl`). The **credential in field `f100`** of that same response is what would let a plain HTTP client fetch segments. It is a params-cipher blob, out of scope and still unsealed. Until it is, HTTP alone cannot play `/hedy/` — this is why P2P exists here.

### 2.4 The dataflow in RBTV+

```
RBTV app (Java/Kotlin)
  -> com.p2pengine.sdk.P2pEngine (SwarmCloud)
  -> init(token=wMbDNH14R, signalConfig=wss://sg1.openaocommunities.top, announce=vip1.openaocommunities.top/v1)
  -> LibDC.initialize() (libdatachannel_wrapper.so, >=1.0.232 else dead)
  -> NAT/STUN timer (stun.swarmcloud.org lookups are normal)
  -> create M3u8Proxy on a local port (initInternal())
  -> parseStreamUrl(http://…/index.m3u8) -> http://127.0.0.1:<port>/… (NO HTTP to CDN)
       │
       └─► ExoPlayer / player plays the LOCAL url
              │
              └─► M3u8Proxy: playlist fetched via headers (calcRBHeaders)
                  segments fetched via WebRTC datachannels from swarm peers
                  announced via signalConfig wss + announce host
```

Key properties from the SDK source (not marketing docs): **one stream at a time**, plain HLS (no LL-HLS needed), Android needs `maven { url 'https://maven.swarmcloud.net/repository/maven-releases/' }`.

### 2.5 What the rooted Realme shows today (2026-11-04)

`com.rblive.app` cache on the rooted phone (`KernelSU`, `uid=0(root)`):

```
/data/data/com.rblive.app/cache/
  NetworkHelper-REQ-CACHE/2a4ad17… → https://fhlsport550.tbak163cluk.xyz/cgi-trace   (200, cf-cache HIT)
  streamCache/78a97b… .0          → https://fhlsport550.tbak163cluk.xyz/token-<…>/cfall/s2001/v3b/<blob>/hedy/sx_917055/index.m3u8
    token-IUIom7CWf…%2FjZC2ozqAfEjOk57WaHUFfDZQkqQtKXU0GRXzd3zVnmvx2e5BNVEEY%2F5MxTUm… 
    = the signed /super/ wrapper (AES-256-CTR from rb-session, §13 of handoff)
  streamCache/af3a7f… .1 (1,014,636 B) , 485829410… .1 (1,021,028 B) 
    = cached media segments (1 MB each) — proof the signed path fetched real TS
```

So RBTV+ **does** sign and fetch over HTTP for the `/super/` family, **and** the swarm is the answer for the `/hedy/` 401 family. Both paths exist in the same app.

## 3. What the Flutter port ships

| Piece | File |
|---|---|
| Pure policy `direct`/`p2p`/`blocked` (+ 6 tests) | `lib/data/p2p/p2p_decision.dart`, `test/p2p_decision_test.dart` |
| Engine wrapper (token, headers, parse, stop, stats) (+ 7 tests) | `lib/data/p2p/p2p_engine_service.dart`, `test/p2p_engine_service_test.dart` |
| Toast `P2P` badge / "via peers" / tap gate | `lib/features/sports/stream_sheet.dart` |
| Player: start → `parseStreamURL` → play `127.0.0.1`, 30 s watchdog, stats chip, stop on dispose | `lib/features/sports/sports_player_screen.dart` |
| Settings: toggle + ack dialog + Wi-Fi-only | `lib/core/play_sources.dart`, `lib/core/settings_service.dart`, `lib/features/settings/settings_screen.dart` |
| Provider | `lib/features/sports/sports_controller.dart` (`p2pEngineProvider`) |
| Vendored plugin | `packages/flutter_p2p_engine/` |

Decisions taken with the user: RB's token (start point), sports only, default **off**, engine **killed** when the player is disposed.

## 4. The port's wrapper (SwarmCloudAdapter → FlutterP2pEngine)

```dart
// lib/data/p2p/p2p_engine_service.dart
static const token = 'wMbDNH14R';  // RB's swarm token
static const announce = 'https://vip1.openaocommunities.top/v1';
static const signalConfig = 'wss://sg1.openaocommunities.top';

FlutterP2pEngine.init(token, config: P2pConfig(...));
FlutterP2pEngine.setHttpHeadersForHls(headers);
final localUrl = await FlutterP2pEngine.parseStreamURL(sourceUrl); // http://127.0.0.1:<port>/…
await FlutterP2pEngine.stopP2p();
```

`P2pEngineService` owns the lifecycle:

- **start** – `init` + `setHttpHeadersForHls(calcRBHeaders equivalent)` + `parseStreamURL`
- **connection wait** – `isConnected()` is **proxy-based** (`currentProxy.isConnected()`), and `currentProxy` is only set *inside* `parseStreamUrl()`. So the wait must come **after parse** (`localUrlFor()` polls 10 s, returns `null` if never connected). Waiting before parse can never succeed.
- **stats** – `P2pStats { peers, p2pBytes, cdnBytes, speedBps }`, ratio = p2p / total. Chip polls at 1 Hz.
- **stop** – `stopP2p()` on leaving the player; the process must not outlive it.

## 5. The Java/Kotlin bug that was fixed in the wrapper (don't undo)

`P2pConfig.Builder.signalConfig(main, backup)` builds `new com.p2pengine.core.signaling.h(main, backup)` (javap on `p2p_engine-3.14.0.jar`). It takes **ONE wss endpoint**, not the `common:p2p:v3` JSON blob. Feeding the whole JSON made the SDK silently fall back to its defaults (`stun.swarmcloud.org`) and never announce at all. **Now `signalConfig` is a single `wss://sg1.openaocommunities.top`** and `signalsConfig(List, List)` exists if several endpoints are wanted (overridable with `--dart-define=P2P_SIGNAL=`).

`initInternal()` builds the local server, NAT/STUN timer and `M3u8Proxy`; `LibDC.initialize()` + a `>= 1.0.232` version gate the rest. Our APK ships `lib/arm64-v8a/libdatachannel_wrapper.so` (5 265 120 B, same size as RBTV+'s).

Measured after the fix on the OnePlus:

```
p2p: engine started (… signal wss://sg1.openaocommunities.top)
p2p: http://ts77.3xstm2.one/super/3x_892702.m3u8 -> http://127.0.0.1:35639/super/3x_892702.m3u8
p2p: proxy connected=false after 10033ms
sports: p2p could not proxy the feed, playing direct
```

Proxy path works. `isConnected()` never turns true. Still no connection to the tracker.

## 6. The blocker that decides the whole thing: whose swarm?

A P2P engine is only as good as the peers in **its token's swarm**.

| Token | Swarm | Result for our feeds |
|---|---|---|
| **RB's own** (`wMbDNH14R`, in the APK, announce `vip1.openaocommunities.*`) | thousands of RB users already watching that channel | segments come from peers → **plays**, exactly like their app |
| **Our own** (free token from `dash.swarmcloud.net`) | our own users only; on day one, one peer (us) | the engine must fetch from the CDN itself → **401** → still nothing |

Using RB's token means:

- our traffic joins **their** swarm, consuming their quota and their CDN's egress;
- their token can be rotated at any release, breaking us silently;
- it is using someone else's credential — same objection as shipping their API keys.

An own token only becomes useful once our app can fetch the media itself (unsolved 401), or once enough of our users watch the same channel at the same time — and even then the first peer still needs a working CDN fetch, which we do not have.

**This needs an explicit decision before any decision is made. Options are in RBLIVE_P2P_PLAN.md §8.**

## 7. Why it still doesn't work in this app

### 7.1 What we verified

- `libdatachannel_wrapper.so` ships (same bytes as RBTV+'s) and loads.
- Init, `setHttpHeadersForHls(calcRBHeaders equivalent)`, `parseStreamURL` all succeed and return `http://127.0.0.1:<port>/…`.
- Signalling hosts are reachable (`stun.swarmcloud.org`, `vip1.openaocommunities.top`, AS signal hosts after `signalConfig` wiring).
- The `stats` listener **never fires**. Peers stay 0 through show attempts.
- One intercept tool could only find "announce + AS signal hosts were contacted, nothing about media."

### 7.2 The remaining theory

A SwarmCloud token is bound to the registered app identity. RB's token authenticates the announce but does not grant swarm membership — or the per-stream `videoId`/headers are missing so no peer materialises.

### 7.3 What doesn't work and why

- **Own token** → empty swarm → must fetch from CDN → 401 → dead.
- **If /hedy/ 401 is solved some other way**, P2P would become unnecessary for those feeds — the swarm just needs one working origin fetch. The origin never worked.

## 8. The settings that guard it (so it doesn't burn data by default)

| Key | Default | What it does |
|---|---|---|
| `p2p_enabled` | off | Master toggle |
| `p2p_warning_acknowledged` | off | Blocking sheet: Enable stays disabled until "I understand, and it is my call" is ticked. Turning off asks first. |
| `p2p_wifi_only` | on | Don't engage the swarm on mobile data |

## 9. Build fixes that were required (do not undo)

1. `packages/flutter_p2p_engine/android/build.gradle`: removed `maven { url "file://$localMavenPath" }` — it produced `file://C:\…` and `:app:mergeDebugAssets` failed.
2. Same file: `compileSdkVersion 33 → 36`, `minSdkVersion 17 → 21` (its own androidx deps demand 34+).
3. `AndroidManifest.xml`: added **`ACCESS_WIFI_STATE`**. The engine polls `WifiManager.getConnectionInfo()` on a timer; without it the process dies with SecurityException on a background thread. This crashed the app on the first P2P run.
4. `MethodHandler.kt` (vendored fix from 2026-10-31): guarded with `Build.VERSION.SDK_INT >= 35` to prevent JNI crash on modern ART (Android 15+ / API 35-37 preview). **Datapack 0 kernel? Actually stock Android 15 API 35.**

## 10. Testing in this tree

```bash
cd /c/Users/user/Downloads/mobiesforapp/tmovies_flutter
/c/src/flutter/bin/flutter analyze lib                      # 0 errors
timeout 500 /c/src/flutter/bin/flutter test                 # ~425 pass, 2 external PlayTorrio fails
/c/src/flutter/bin/flutter build apk --debug --target-platform android-arm64 \
    --dart-define=START_ROUTE=/sports
export ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
"$ADB" -s 3B15CQ0147B00000 install -r build/app/outputs/flutter-apk/app-debug.apk
```

Enabling P2P without the UI (debug build is debuggable):

```bash
"$ADB" shell run-as com.tmovies.flutter cat shared_prefs/FlutterSharedPreferences.xml
#   <boolean name="flutter.p2p_enabled" value="true" />
#   <boolean name="flutter.p2p_warning_acknowledged" value="true" />
#   <boolean name="flutter.p2p_wifi_only" value="false" />
"$ADB" push prefs.xml /data/local/tmp/prefs.xml
"$ADB" shell run-as com.tmovies.flutter sh -c 'cp /data/local/tmp/prefs.xml shared_prefs/FlutterSharedPreferences.xml'
```

Token/signal overrides: `--dart-define=P2P_TOKEN=…`, `--dart-define=P2P_SIGNAL='{"AS":[…]}'`.

## 11. Live URLs from today (2026-11-04) — what to feed P2P

Freshly decoded from `/api/stream/detail` against `https://apis-data10.tcllu137fien.ru` with UA `rbapp/--dg-snd-app-30323/3.0.323/android_35_15/google_Pixel_8_arm64-v8a/Asia_Kuala_Lumpur/en` and `Origin: https://www.rbtv77.com`:

| Match | Feed | Decoded upstream (pass this to `parseStreamURL`) | Playlist probe | Segment probe |
|---|---|---|---|---|
| FC Osaka vs Roasso Kumamoto | 919921 `TyR` site 2001 | `http://play.10xstm2.top/hedy/sx_919921/index.m3u8` | 200 `#EXTM3U` (524 B) | 401 `Authorization Required` (179 B), even with `Range` |
| Bengaluru B vs Bangalore Dream United FC | 922146 `YT` site 2001 | `http://ts77.3xstm2.one/super/3x_922146.m3u8` | 403 raw (signed path only) | — |
| Dalian Football School Women vs Shandong Jinghua Women B | 919622 `TyR` site 2001 | `http://play.10xstm2.top/hedy/sx_919622/index.m3u8` | 200 `#EXTM3U` (523 B) | 401 |

Live list (football `sportType=1`, `language=0`) currently: 170 matches, 5 started-with-feeds — exactly the candidates above plus 4517731/4517732 (Women's China).

> If `parseStreamURL` errors with "proxy did not connect", the engine is doing its job — the swarm just isn't handing us a peer. If it returns `http://127.0.0.1:<port>/…` and mpv shows frames, the swarm was the answer all along.

## 12. Decision history (pick one, record it, don't drift)

This is a **decision, not a bug fix**. Pick one and write it in `RBLIVE_P2P_PLAN.md` §8:

| Option | What it means | When to pick it |
|---|---|---|
| **1. Use RB's token by default, README discloses it** | Ships working-in-theory P2P, accepted risk of rotation and "someone else's credential" | Personal build, you accept silently breaking on their next release |
| **2. Keep token behind `--dart-define`, default own token** | Ships an empty swarm; doc says why | Public build, you want legal cleanliness over features |
| **3. Pull P2P and leave it code that never ships** | Sports stays list+sheet, feeds that need it show "via peers (needs P2P)" greyed | Never — feature is the product for these feeds |
| **4. Solve the 401 without P2P** | Unseal `f100` / find the CDN credential | Only if someone can actually deliver the unseal (params cipher) |

Today we ship (1). The next engine fix is not in Dart — it's resolving **why the tracker never hands us a peer**.

## 13. Open questions / what would confirm it

1. **Instrument the native engine directly.** The `P2P_SELFTEST` dart-define exists to start the engine at launch, `parseStreamUrl` a known `/super/` URL, and log `isConnected()` / `getPeerId()` / SDK logs for 30 s. That is the cheapest next experiment.
2. **Check whether RBTV+ is playing via the swarm or via a signed URL we haven't found.** Signed token + `streamCache/*.1` 1 MB segments suggest the `/super/` path uses the CDN directly via signing, not P2P. If the `/hedy/` feeds (401) are *also* fetched via a not-yet-found signed path, P2P is unnecessary.
3. **Capture a full RBTV+ session with `tcpdump` + root.** Show exactly where media bytes come from (peer IP vs CDN IP) and count TCP vs UDP by uid. That is the missing differential.
4. **Test whether the swarm actually has other peers for a big match.** Small women's leagues on a Tuesday may simply have <2 viewers at once. Try a top-tier fixture before concluding the engine is broken.

## 14. Files to read if you forget all of this

- `docs/RBLIVE_P2P_PLAN.md` (265 lines) — the plan, token decision, integration shape
- `docs/RBLIVE_SPORTS_PLAN.md` §11–§13 — device evidence, the `signalConfig` bug, proxy logs
- `handoff.md` §11 (RB provider), §12 (P2P build + no peers), §13 (`/super/` solved)
- `lib/data/p2p/p2p_engine_service.dart` — RB token, announce, signalConfig, iframe domains, `calcRBHeaders` mirror
- `lib/data/p2p/p2p_decision.dart` — when P2P is chosen

## 15. Privacy / credibility notes

- This is a **personal build**. Using another app's SwarmCloud token is a credential reuse, same class as shipping their API keys.
- P2P means **upload**. This engine swaps segments with strangers. The settings say so ("I understand, and it is my call") and the stats chip shows peer count/bytes. Don't hide it.
