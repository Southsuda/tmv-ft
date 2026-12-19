# RB Live (rbtv77) — new sports provider

Status: **plan.** Everything below marked *verified* was re-checked today against the live API from this
machine (2026-10-24), not taken on trust from `steam.md`. Where the md was wrong, this says so.

Source analysis: `Downloads/mobiesforapp/steam.md` (APK `appsport.apk`, `com.rblive.app` 3.0.323,
jadx + REA). That work stands; this plan is the integration plus the corrections the live run forced.

---

## 1. What was verified today (and what the md got wrong)

| Claim | Result |
| --- | --- |
| `/sfverx/api/match/live?language=1&sportType=1&stream=true` with the rbapp UA + Origin | **200, 253 KB protobuf, 363 matches** |
| `PBResponse.data` = field 10 | confirmed |
| Match `matchId/startTime` at fields 1 / 3 | confirmed |
| Match title at `1/30/2` | confirmed — `f30 → f2` = `"Orlando City vs New York City Football Club"` |
| Match `field 1/4` = status (103 = has streams, 10000 = none) | **not present in this build's match message.** Status has to come from `detail` (stream count), not the list |
| `/sfverx/api/match/detail` → `data.f1` match, `data.f2` streams | confirmed; a live match returned **11 streams** (`1X EN`, `TV EN`, `Fubo US`, `DZ IT/FR/PT`, `TD Arabic`, `TUV TH`, `TV VN`, `TyR`, `M+ LALIGA`), all `siteType 2001` |
| Stream fields: id 1, name 3, url 4, siteType 9, cdntype 11, matchId 50 | confirmed |
| `/api/stream/detail` → `rb-session` response header + ciphered url | confirmed (`rb-session: c3f0268e-…`) |
| `url = ROT47(raw)[8:]` | **confirmed twice**, incl. `http://play.10xstm2.top/hedy/sx_893121/index.m3u8` |
| That URL plays | **200, `application/vnd.apple.mpegurl`, live HLS, 3 s segments** (`#EXTM3U … 1792844006733.ts`) |
| "`rb-session` is required for the CDN" | **host-dependent, not universal.** The working host answered 200 with only the UA — so send it, but never gate playback on it |
| CDN hosts rotate / geo-DNS | **confirmed from the other side**: same match, `3xstm2.one/super/…` → **403**, `10xstm2.top/hedy/…` → 200. Stream *order* is not a health order |
| `/api/user/info` | 200 → `111.90.148.185`, country **MY** (so geo is not the blocker; the 403s are host-level) |

Two consequences the md's recipe does not cover:

1. **Per-stream liveness probing is mandatory.** The first stream is not the best stream; some hosts
   refuse. The picker must probe and rank by what actually answers (the app already does this for
   scraped movie sources — `data/scrapers/source_probe.dart`).
2. **`stream=true` does not mean "live now".** The list includes fixtures that have not started; their
   `detail` returns 0 streams. The screen has to distinguish "live", "upcoming" and "no feeds yet"
   instead of offering a Play button that leads to `code=900404`.

---

## 2. Where it plugs into the existing app

The sports layer is already shaped for this — a new provider is mostly a service + an enum entry:

| Existing piece | Change |
| --- | --- |
| `models/sports/sports_models.dart` → `SportsServer` | add `rbLive('RB Live', '🏟️', 'https://apis-data10.tcllu137fien.ru')` |
| `services/sports/sports_service.dart` | add `loadRbLiveMatches()` and `resolveRbLiveStreams(rawSourceKey)` alongside the Streamed/PPV methods |
| `features/sports/sports_controller.dart` | the `state.server == SportsServer.streamed ? … : …` branch becomes a switch with three arms |
| `SportEventItem` | reuse as-is: `id`=matchId, `title`=f30 title, `homeTeam`/`awayTeam`+badges from the team blocks, `timestampSeconds`=start/1000, `category`=league name, `isLive`=started && has feeds, `rawSourceKey`=`rb\|<matchId>\|<sportType>` |
| `SportStreamSource` | `name` = stream name (`1X EN`), `url` = decoded URL; the language suffix parses into `language` |
| Playback | the rbLive URLs are **plain HLS**, so `PlayerSurface`/`LivePlayerScreen` play them; headers (UA, Origin, Referer, `rb-session`) must reach the player (`LivePlayerScreen` already takes `headers`) |

New files:

```
lib/services/sports/rblive_proto.dart      # minimal protobuf wire reader + typed bindings
lib/services/sports/rblive_crypto.dart     # rot47 + decodeStreamUrl (pure)
lib/services/sports/rblive_service.dart    # list / detail / streamDetail / probe, UA, hosts
test/rblive_proto_test.dart                # the three captured fixtures
test/rblive_crypto_test.dart               # ROT47 vectors incl. the md's example
```

---

## 3. Protobuf without `.proto` files

There is no schema file, only field numbers recovered from jadx. Options:

| Option | Verdict |
| --- | --- |
| `protobuf` package + hand-written `.proto` | heaviest path (build_runner, generated code) for ~15 fields we already know |
| **Minimal wire reader (~150 lines, no dependency)** — **recommended** | varint / length-delimited / fixed32 / fixed64, unknown fields skipped by wire type, then typed accessors (`fieldString(map, 30, 2)`) |
| `json` | not available; the API is protobuf-only |

The reader must be **tolerant by construction**: skip any field it does not know, and never throw on a
truncated optional — a provider that adds fields must not break the screen. Typed accessors, not raw
field walking, so the field numbers live in one file:

```dart
class PbField { final int number; final int wireType; final Object value; }
List<PbField> pbDecode(Uint8List bytes);

// rblive_proto.dart — the only place field numbers appear
class RbMatch { … static RbMatch? fromBytes(Uint8List) }
class RbStream { final int id; final String name; final int siteType; final String cipherUrl; }
class RbStreamDetail { final String session; final RbStream? stream; }
```

Captured fixtures (already saved, trimmed to keep the repo small):

```
test/fixtures/rblive_live_list.bin        11 777 B  (5 matches)
test/fixtures/rblive_match_detail.bin      1 092 B  (11 streams)
test/fixtures/rblive_stream_detail.bin       174 B  (url + session)
```

---

## 4. Transport rules

- **UA** (`AppUtils.rbUA()`), built once:
  `rbapp/--dg-snd-app-30323/3.0.323/android_35_15/<brand>_<model>_<abi>/<tz>/<lang>`.
  Brand/model from `Build`/`Platform`, ABI from `Platform.version`/`Abi`, timezone from
  `DateTime.now().timeZoneName`, language from the app setting. A fixed, plausible UA works today, but
  it is the thing a provider bans first, so it stays a single function with a test.
- **Hosts**: primary `apis-data10.tcllu137fien.ru`; keep a small ordered list (the md saw several
  `apis-data*`); `apis-live…` is a WAF stub (`oklm`) and must never be tried.
- **`rb-session`**: read from the `stream/detail` response headers, carried into the player and into the
  per-stream probe. Optional in practice; never a reason to refuse playback.
- **Probe** (new, this is the md's gap): for each resolved stream, `HEAD` then a 2-byte ranged `GET` of
  the m3u8 with the player headers; 2xx/3xx = playable. Reuse the shape of
  `data/scrapers/source_probe.dart` (bounded concurrency, 4 s each) so the sheet opens fast. Streams that
  fail are shown greyed with "host refused (403)" rather than silently dropped — same honesty as the
  movie picker.
- **Re-resolve on failure**: if the chosen stream 404s/403s at play time, call `stream/detail` again
  (new session, possibly a new CDN host) and fall back to the next probed stream.

---

## 5. UI

The Sports tab already has a server chip row (`streamed` / `ppv`) — rbLive becomes a third chip, so no
new navigation.

- **Event card**: league name + team names + badges + kickoff ("Live 34′"-ish only if started), and a
  state pill: `LIVE` / `UPCOMING 19:45` / `FEEDS PENDING`.
- **Play**: tapping a card resolves `detail` → streams → probes → opens the stream sheet with the feeds
  that answered, best-first (prefer names containing a language the user's subtitle setting matches, then
  the rest). Feeds that failed show greyed with the reason.
- **No streams yet** (0 feeds, or `code=900404`): sheet says "No feeds for this match yet — checked at
  HH:MM" with a refresh, instead of an empty list.
- **Player**: reuse `LivePlayerScreen` (it takes `headers`) — it already has the live-profile UI, and
  pressing back returns to the same list.

---

## 6. Failure modes and what the user sees

| Failure | Handling |
| --- | --- |
| CDN host 403/DNS-dead for *every* stream (the md's NXDOMAIN case) | sheet: "All feeds refused — the CDN rotates; try Refresh in a minute", plus a retry that re-runs `stream/detail` |
| API host down / changed `apis-data*` | ordered host list, then the server chip shows "RB Live unavailable" and the other two servers keep working |
| Protobuf shape drift | unknown fields skipped; missing `title` falls back to `homeTeam vs awayTeam`; a match with no title and no teams is dropped, not rendered blank |
| Stream dies mid-match | player shows the error and offers the other probed feeds (the sheet is one tap away) |
| Geo/IP block | `/api/user/info` is called once on first load and its country logged, so a support question ("it works on Wi-Fi but not on mobile") has an answer in the log |

---

## 7. Tests

| Test | What it pins |
| --- | --- |
| `rblive_proto_test.dart` | live list fixture → 5 matches with ids/titles/times; match detail → 11 streams with ids and names; stream detail → the decoded URL and session |
| `rblive_crypto_test.dart` | the md's example vector `rCf\|!=Ec9EEAi^^A=2J]…` → `http://play.0xstm2.top/hedy/sx_886663/index.m3u8`, plus the live one (`sg-tsv7…` → `3x_891563`), plus the `[8:]` boundary (a 7-char input must not throw) |
| `rblive_service_test.dart` (fake Dio) | host fallback order, UA shape, 900404 → empty + friendly reason, probe drops a 403 and keeps a 200 |
| Controller | switching to rbLive loads matches and sets the category list; switching away leaves no rbLive state behind |

Fixtures are real captured bytes, so a field-number change upstream fails a test rather than emptying
the screen.

---

## 8. Build order

| # | Step | Done when |
| --- | --- | --- |
| 1 | `rblive_crypto.dart` + tests | ROT47 vectors pass (fastest possible win, pure) |
| 2 | `rblive_proto.dart` + tests on the three fixtures | 5 matches / 11 streams / url+session parsed |
| 3 | `rblive_service.dart`: list + detail + streamDetail, host fallback | `loadRbLiveMatches()` returns ~363 events in the app log |
| 4 | `SportsServer.rbLive` + controller branch + card/state pills | the Sports tab lists real matches under a third chip |
| 5 | Stream sheet + probe | tapping a live match lists only feeds that answered, with names/languages |
| 6 | Playback with headers | a live match plays in `LivePlayerScreen`; log shows the resolved URL and session |
| 7 | Failure paths | kill the CDN host (block one domain) → sheet reports refused feeds, no crash; 0-feed match shows the "feeds pending" state |

Steps 1–3 need no device; 4–6 are verified on the OnePlus with logcat; step 7 is a deliberate break.

---

## 9. Risks

- **Hosts rotate** (md: NXDOMAIN observed). Mitigation: host list + probe + re-resolve; do **not**
  hardcode the CDN.
- **The API is an unofficial private API of a piracy app** — it can add auth, activation codes, params
  cipher or pinning at any release. The md's note that activation was not needed applies to this build
  only. The provider must therefore fail soft: rbLive disappearing must leave Streamed/PPV working.
- **Legal**: same class as the app's existing sports scrapers (third-party streams), not something this
  plan changes. Worth saying plainly: it is a pirate IPTV aggregator, and that is a user decision, not a
  technical one.
- **No EPG, no replay** — live only. Do not pretend otherwise in the UI.
- **Data** — a 3 s-segment HLS at sports bitrates is data-hungry; the phone-on-mobile case deserves a
  bitrate note in the sheet (the existing player shows stats but not bitrate).

---

## 10. Decisions I need from you

1. **Scope for v1**: live matches only (`sportType=1`, football) or also the other sport types the count
   endpoint advertises (basketball 2, tennis 3, …)? *Recommended: football first, then widen — the
   endpoint already takes `sportType`.*
2. **Server chip order**: add RB Live third, or make it the default when it has more live matches than
   Streamed?
3. **Probing cost**: probe every stream (up to ~11 per match, ~4 s worst case) or only probe lazily as
   the user picks? *Recommended: probe all, bounded to 6 s total, because a 403 feed in the list is
   worse than a wait.*
4. **Fallback when a stream dies mid-match**: auto-switch to the next probed feed, or show the sheet?
   *Recommended: show the sheet — auto-switching sports feeds loses the user's place in the match.*

---

## 11. What the build taught us (2026-10-24, after implementing)

Everything in §1 held, plus four things only the device and full payloads revealed.

### 11.1 The API has a `language` code — 0 is English

`language` is an integer code, not a tag:

| value | result |
| --- | --- |
| `0` | **English** — "United States Major League Soccer", "Orlando City", "New York City FC" |
| `1` | Simplified Chinese — 美国职业大联盟联赛, 奥兰多城, 纽约城 |
| `2` | Traditional Chinese — 美國職業大聯盟聯賽, 奧蘭多城 |
| `3` | HTTP 499 |

The source notes used `language=1`, which is why the cards showed Chinese league/team names while the
player's title bar said "Orlando City vs …": the fixture **`title` field (match f30.2) is English in
every language**, only the league name and team names are localised. `RbLiveService.rbLanguage = '0'`
fixes it; the card can now prefer `homeTeam`/`awayTeam` and keep the English title as the fallback.

### 11.2 A 200 playlist does not mean a playable feed

Live check of the feed the earlier run called "playable":

```
http://play.10xstm2.top/hedy/sx_887235/index.m3u8      -> 200 (application/vnd.apple.mpegurl)
http://play.10xstm2.top/hedy/sx_887235/1792847744620.ts -> 401  WWW-Authenticate: Basic realm="Please input password"
```

Segments sit behind **nginx Basic auth**. No header combination unlocks them (UA / Origin / Referer /
`rb-session` header / `rb-session` cookie / four Basic guesses were all tried). The
`/api/stream/detail` stream object carries a **64-byte binary field `f100`** that is almost certainly
the sealed credential, and unsealing it needs the app's params cipher — the exact area the notes
deliberately skipped ("`/api/common/params` 34 KB custom cipher (not needed for this path)").

Consequence for the provider, implemented:

* `_probe()` now fetches the playlist **and** one segment (following a master playlist to a variant
  once). Playable means the media answered, not just the manifest.
* A feed that 200s its manifest and 401s its media is shown greyed as
  **"media needs auth (401)"** instead of hanging the player on a spinner.
* All four sport types share this path, so nothing claims to play when it cannot.

**Status right now (20:30, from this network):** every live feed of `sportType 1/2/7/14` is
playlist-only — `/super/…` manifests 403, `/hedy/…` manifests 200 with 401 media. The resolver, the
list, the sheet and the player hand-off are all verified; the media itself needs the missing credential.

### 11.3 UI facts worth keeping

* `showModalBottomSheet` + `Flexible`/`shrinkWrap` inside a `mainAxisSize.min` column renders **zero
  height** on the OnePlus (blank screen, route present). The pattern that works in this app is the one
  `source_picker_sheet.dart` uses: `DraggableScrollableSheet(expand: false)` → `Column` →
  `Expanded(ListView)`. `StreamSheet` is a public widget with four widget tests so this cannot regress.
* Three server chips did not fit side by side: the row is now a horizontal `ListView` of `ChoiceChip`s.
* A card header with a long league name (`CHINESE FOOTBALL LEAGUE 1`) overflows unless the label is
  `Expanded` + ellipsis.
* A debug hook that called `switchServer` from `build` (even via `Future.microtask`) left the whole
  screen blank with no exception in logcat. Post-frame callbacks are the only safe place.

### 11.4 Verified on device

```
sports: rbLive loaded 560 matches (1,2,7,14) from https://apis-data10.tcllu137fien.ru
sports: rbLive match 4433208 resolved 11 feeds, 6 playable      <- before the segment probe
sports: rbLive match 2254782 resolved 1 feeds, 0 playable       <- after it (media 401)
native player open: http://play.10xstm2.top/hedy/sx_892013/index.m3u8   (spinner: segments 401)
```

---

## 12. Media authentication: what the APK does, and what it does not reach (2026-10-24, late)

Mobile data gives the same 403/401 as the home fibre, so this is not IP gating. I decompiled the
shipped APK (jadx 1.5.1, `classes2.dex`, 2 059 classes) and read every media-related layer. All of it
is now mapped — and **none of it supplies a credential for the `/hedy/` or `/super/` URL families** the
API hands out.

### 12.1 `/api/common/params` is plain ROT47 — the whole live config is readable

34 493 printable chars, ROT47 → JSON with 14 keys:

```
common:cdnSmartLink           common:cdnSmartLink:app      common:p2pconfig
common:p2p:v3                 common:web:client            common:web:sw2
g_player_domains              common:ad / ad:app / ad:app-sdk …
```

Relevant values today:

```json
"common:cdnSmartLink:app": { "enable": true, "validHttpCodes": [200,206,404,408,999],
                             "allowedSegmentFiles": [".xml",".mpd",".json",".ts",".fmp4"],
                             "auth": { "salt": "00" }, "minFetchTimeout": 3.2, "maxRetryTimes": 2 }
"g_player_domains.snd": ["https://lola77.30nqt3mainfkyl16mirror.cfd/", …]
"common:p2pconfig.playerConfigV2.rbHeaders": { "referer": "https://teagan01bp.mvksstick9uq6cprotection.cfd/",
                                              "origin":  "https://teagan01bp.mvksstick9uq6cprotection.cfd" }
```

### 12.2 `f100` in `stream/detail` is AES-encrypted "original info"

`RBCrypto.decodeOriginalInfo` = `AES/CBC/PKCS5` with the key/IV baked into `AppEnvParams`:

```
STK (base64) dUU1R2szRnZwTjVqUlF4RHVqdUQzdnVX  -> 32-byte key  uE5Gk3FvpN5jRQxDujuD3vuW
STI (base64) dGhaOURIa0RXeGo1SmNwOQ==          -> 16-byte IV   thZ9DHkDWxj5Jcp9
```

Decrypting the 64-byte field yields `PBDataStreamOriginalInfo { url = field 4, headers = 20 }` — and for
every feed tested the URL is **identical** to `rot47(f4)[8:]`. So "original" is not a privileged
address; it is the same CDN URL. (`withOriginal=true/false/absent` all return the same thing.)

### 12.3 The two injectors, and their triggers

| Layer | Trigger | What it does |
| --- | --- | --- |
| `HlsInjectManager` (STINJ) | URL matches `http.*?/v3b/.*?nUE0pUZ6Yl9fnKMyL2EhYaW1oKAjo3W0YzAioD.*?/.*\.ts` | swaps host, adds `X-Playback-Session-Id`, `referer/origin https://xiaolin.live` |
| `CdnSmartLinkManager` (CSL) | URL query contains `_ctump`, `_ctutt` or `_ctuph` | rewrites to a smart-link host; the params carry `bruDecode`d (`sub(8)` → urlDecode → rot13 → base64) targets |

Neither trigger is present in the URLs the API returns for this build: playlists reference plain
`1792xxxxxx.ts` segments, and no `/v3b/` path appears. The STINJ header set, the CSL salt, the rotating
`rbHeaders` referer/origin, and all three `g_player_domains` origins were tried against both failing
families — 401 and 403 in every combination.

### 12.4 Verdict

* `/hedy/…` manifests: **200**; their `.ts` segments: **401 `WWW-Authenticate: Basic`** regardless of
  UA, Origin, Referer, `rb-session` (header or cookie), `X-Playback-Session-Id`, or Basic guesses.
* `/super/…` manifests: **403** regardless of the same set.
* The remaining candidate is the **swarmcloud P2P layer** (`common:p2p:v3`, token `wMbDNH14R`): when it
  is active the player pulls segments from the swarm rather than the CDN, which is exactly how a
  Basic-auth CDN becomes watchable. That is a separate implementation (Dart swarmcloud/Cdnbye engine),
  not a header fix.

**Next diagnostic, cheap and decisive:** install the original `appsport.apk` on the OnePlus and try the
same match. If it plays, the P2P layer is confirmed as the missing piece; if it also fails, these feeds
are simply dead for everyone right now and the provider should stay "list-only" until they come back.

### 12.5 The `/super/` 403s are a network-level host block, not a per-stream refusal

Interrogating `sg-tsv7.3xstm2.one` (the family that served `/super/3x_<id>.m3u8`) directly:

| Request | Result |
| --- | --- |
| `/super/3x_891563.m3u8` with rb UA | **403** `<!DOCTYPE HTML…403 Forbidden…You don't have permission>` |
| same, + `Origin`/`Referer` of `rbtv77.com` | 403 |
| same, browser UA | 403 |
| same, `Referer` = the CDN host itself | 403 |
| same, `Referer`/`Origin` = a `g_player_domains` host | 403 |
| `/` and `/super/` (no stream at all) | **403**, identical body |
| https | TLS handshake failure |
| DNS | `163.181.82.223`, `Server: Tengine` |

Every path on that host answers 403 to this network, including the root. So the block is at the CDN
edge (Tencent/Tengine, almost certainly geo/IP ACL), not per stream and not a header game. The RB app
cannot play those either from here — it simply falls through to the sources that do answer (its player
was on `play.10xstm2.top/hedy/…`, the Cloudflare family whose manifests open).

That makes the two families genuinely different failures, and the sheet now says so:

* `host blocks this network (403)` — nothing to try, the whole host is closed to us.
* `media needs auth (401)` — manifest opens, segments need their session; the only route ever observed
  to those is the swarm.

## 12.6 The `/super/` 403 is a **Referer ACL**, and that host also runs RTMP (2026-10-25)

§12.5 is wrong about the cause. Tengine says so itself in a response header, on **every** path of
`ts77.3xstm2.one` including `/`:

```
HTTP/1.1 403 Forbidden
Server: Tengine
X-Tengine-Type: live
X-Tengine-Error: denied by Referer ACL
Via: cache20.sg12
```

So it is not a geo/IP block — the edge is refusing the **Referer**, i.e. Alibaba CSS hotlink protection in
whitelist mode (empty referer also denied). Everything below was measured from the home network on
2026-10-25 against a feed that was live at the time (`Navarrete vs Foster`, match 2254852 →
`http://ts77.3xstm2.one/super/3x_892702.m3u8`).

| Attempt | Result |
| --- | --- |
| no Referer, curl, ruby UA, browser UA | 403 referer ACL |
| Referer = `rbHeaders.referer` (`https://teagan01bp.mvksstick9uq6cprotection.cfd/`) | 403 |
| Referer = each of the **84** `playSiteDomains` / every brand domain / `g_player_domains` / `iframePlayerDomains` | 403 (84/84) |
| Referer = CDN host itself, `kunlunsl.com` CNAME target, `example.com`, `google.com` | 403 |
| Referer/Origin from the app's `getPlayerHeadersByIframe()` + `rb-session` from `stream/detail` | 403 |
| DoH-resolved edges (`163.181.100.189-192` via dns.google, `43.109.37.217-220` via Cloudflare) instead of ISP DNS (`163.181.81.64-67`) | 403 on all 8 |
| **RTMP** `rtmp://ts77.3xstm2.one/super/3x_892702` | TCP+handshake **OK** (server 13.14.10.13), `connect app=super` **accepted**, then the socket is closed on `play` → ffmpeg `I/O error` |

Extra facts worth keeping:

* `http://play.10xstm2.top` (Cloudflare family) answers a 7-byte **`ok rtmp`** catch-all on any unknown
  path — so its 200 on `/super/…` is *not* a playlist. Only `/hedy/…` is real there.
* `ts77.3xstm2.one:1935` and `sg-tsv7.3xstm2.one` (the same four IPs) both speak RTMP; the Cloudflare
  family has no RTMP listener. Wildcard-DNS siblings (`ts1…ts11`, `sg-tsv1…6`, `tsv8/9`) do not resolve —
  only `ts77` and `sg-tsv7` exist.
* `appsport.apk` ships **`librtmp-jni.so`** (the ExoPlayer RTMP extension) *and* `libdatachannel_wrapper.so`
  (swarm P2P), so the app can do both. jadx on `classes2/3.dex` (`%LOCALAPPDATA%\Temp\rbapk/out2`) is
  where the URL handling lives; the player view itself is in `classes.dex` (not decompiled).
* `stream/detail` for a `/super/` feed carries **no extra address**: f1 id, f2 sportType, f3 name,
  f4 the same rot47 URL, f9 siteType, f50 matchId, f100 the sealed "original info" (same URL), f101 empty.
  Every decoded header set was tried and none opens the host.

### Device reality check (OnePlus, RBTV+ 3.0.323)

The player screen for that match lists four sources — `TV EN` (= the `/super/` URL), `Movistar2`,
`Now IT`, `SKY IT` (the three `/hedy/` ones). Two things the earlier session did not know:

1. **A feed does not start on its own.** The player sits on a dark loading frame indefinitely; pixels only
   appear after a source chip is tapped.
2. **Every source tap is gated behind a rewarded ad** — the screen turns bright and moving for 10–25 s and
   the focused window is `com.mbridge.msdk.reward.player.MBRewardVideoActivity` (Mintegral), an OCR of it
   reads a Shopee "BELANJA SPESIAL DISKON" creative. BACK dismisses it and the player resumes on a real
   frame (OCR read a broadcast hashtag `#AlmeriaRea` and the source chips). Ads are configured
   `timeFrameSeconds: 10, timeFrameLimit: 2` per region, so two taps = two ads.

**Therefore "the TV EN source plays" is still not proven**: the bright frames seen after tapping `TV EN`
were the ad, not the feed. The differential test that settles it is to wait out the ad (BACK), confirm
the picture, then tap `TV EN` and watch whether pixels keep coming or the player goes back to the dark
loading frame. It costs one more ad; do it once, deliberately.

If `TV EN` does play, the only remaining mechanisms are (a) the swarm (segments from peers, the CDN never
answers us) or (b) a referer value that is not in the app's own config (rotated server-side). If it does
not play, §12.5's practical conclusion stands for a better-documented reason and the sheet's
`host blocks this network (403)` wording should become `host refuses this network (403 referer ACL)`.

One more ad caveat measured on the second run: the rewarded ad ended on a **static Shopee end-card with no
close button**, and BACK did not dismiss it (`mCurrentFocus` stayed on `MBRewardVideoActivity`, the frame
froze byte-identical). `am force-stop com.rblive.app` was the only way out. So the differential test below
is not reliably automatable — budget for it being hands-on, and never leave the app running unattended.

### 12.6.1 Two more things the APK does with a play URL (jadx, classes2.dex)

* `UrlTools.signPlayUrl(playUrl, rbSession)` — AES-256-**CTR** (`a7981cc9eb2f4d19dcfea57b101ecd89` /
  iv `8017d3a8f1400d2f`) over the `rb-session` string, base64, `Uri.encode`, plus a trailing `a`, inserted
  as a **path segment**: `https://<host>/token-<tok>a/<rest>`. `PPManager.viaRB` is
  `p2pProxy(signPlayUrl(url, session), calcRBHeaders())`, i.e. the player is handed the *signed* URL through
  the P2P proxy. Note the rewrite hardcodes `https://<host>/` — for the `http://` `/super/` URLs it is a
  no-op, so those go out unsigned.
* Tried by hand anyway: token path on the `/super/` host, with and without the iframe referer → **403**
  (http) / TLS handshake failure (https).
* `UrlTools.genChannelIdFromM3u8` — the P2P channel id is the URL with `/token-…/` replaced by
  `pxp240717/` and the query stripped. Worth matching if the swarm is ever revisited, because an
  announce for a different channel id would find no peers and look identical to an empty swarm.
* `/api/stream/detail` with every `digit` (`snd,trd,foth,fith,seth,eith,nith`) × `withOriginal` true/false
  returns the **same** address for a `/super/` feed, so there is no per-digit host variant to escape to.

Scan result the same evening (26 in-play matches): no match was all-`/super/`; `/super/` feeds only ever
appear *beside* `/hedy/` ones (boxing `TUV TH`, NBA `AI EN`/`AI TH` on `sg-tsv7`, MotoGP `VUS`), so a
"match that only has /super/" test cannot be set up by picking a fixture.

## 12.7 Device measurement: RBTV+ never touches the `/super/` CDN (2026-10-25)

Realme RMX3888 (KernelSU-Next v3.2.2, manager hidden as `kwlkkw.odbaum.pebxnq`, custom kernel, `/data`
mounted as `/dev/enforce_fake`). RBTV+ 3.0.323 installed as **uid 10304**. Shell can read every uid's
sockets on this device (unlike the OnePlus), so this was measured with no root:

```
LISTEN  :::39365                       <- local proxy (SwarmCloud engine)
LISTEN  :::38195
ESTAB   127.0.0.1:39365 <-> 127.0.0.1:46376   (player <-> proxy, both directions)
ESTAB   -> 104.21.78.41:443, 172.67.71.50:443, 104.21.30.16:443, 172.232.251.168:443,
          47.237.184.89:443 (x3, Alibaba), 34.126.116.60:9377, [2606:4700:…]:443  (Cloudflare)
ESTAB   -> 1.1.1.1:443, 9.9.9.9:443, 8.8.8.8:443, 94.140.14.14:443   (the APK's DoH resolvers)
UDP6    ~15 unconnected sockets (WebRTC / QUIC shape)
```

What is **absent** while the match is in the player and the picture moves:
* **no socket at all to `163.181.x`** — the `/super/` Tengine edge is never contacted;
* **no `:1935`** — the RTMP path is not used either;
* **no `:80` to anything** — and every feed of that match is plain `http://` (both `/super/` on Tengine and
  `/hedy/` on `play.10xstm2.top`), so *whichever* source was selected, it was not fetched from the CDN
  over HTTP.

Playback was real: consecutive screenshots differ over the whole video area
(diff bbox `(2,37)-(1077,711)`, per-frame mean ~50/47/57). The player only ever talks to
`127.0.0.1:39365`.

**Conclusion: the app plays these feeds through its localhost P2P proxy, not through the CDN, which is why
the Referer ACL never applies to it.** The 403 is real for anything that asks the CDN directly — including
our app — and the only route left is to make our own engine behave like theirs.

Device recipe that worked (Realme, 1080x2400): `uiautomator dump` on RBTV+ returns the row and chip nodes;
tap the **row body** to open the player (the play `ImageView` does nothing); source chips sit at
y≈747-906; every chip tap opens a Mintegral rewarded ad (`MBRewardVideoActivity`) and **BACK can escape
into the Play Store** — one BACK dismissed the ad, another left the app for a SnackVideo listing.

### What our engine must match (delta list for the swarm route)

| Setting | Theirs | Ours today |
| --- | --- | --- |
| token | `wMbDNH14R` | same |
| announce | AS-HK: `vip1.openaocommunities.top/v1`, `…sbs/v1` (v3 config) | same hosts, but announced via the older `.cfd` list |
| tracker zone | region-driven (AS/HK/SG) | hardcoded `TrackerZone.HongKong` |
| `sharePlaylist` | **true** | **false** ("we are a viewer, not a relay") |
| HLS headers | `rbHeaders` (referer+origin) **overridden** by a random `trd.iframePlayerDomains` referer/origin | `playHeaders(session)` only |
| channel id | `genChannelIdFromM3u8` — URL with `/token-…/` → `pxp240717/`, query stripped | whatever `parseStreamURL` derives |
| result | peers, playback | `peers 0`, watchdog → CDN fallback → 403 |

`sharePlaylist` and the channel-id derivation are the two most likely reasons our announce found no swarm:
a different channel id looks exactly like an empty swarm, and `sharePlaylist:false` may exclude us from
playlist-sharing peers.

## 12.8 The engine never connects — what the SDK 3.14.0 jar actually says (2026-10-25)

`javap`/jadx on `com.swarmcloud:p2p_engine:3.14.0`
(`~/.gradle/caches/…/p2p_engine-3.14.0.jar`) settled two things and exposed one bug of ours:

* **`signalConfig(String, String)` takes ONE wss endpoint, not a JSON blob.** The bytecode is
  `new com.p2pengine.core.signaling.h(main, backup)`. We were passing the whole
  `common:p2p:v3` JSON string, so the SDK silently fell back to its defaults — which is exactly why the
  device log resolved `stun.swarmcloud.org` and nothing of ours. Now
  `P2pEngineService.signalConfig` is `wss://sg1.openaocommunities.top` (overridable with
  `--dart-define=P2P_SIGNAL=`), and `signalsConfig(List, List)` exists if several endpoints are wanted.
* **`P2pEngine.isConnected()` is proxy-based** —
  `return currentProxy != null && currentProxy.isConnected()` — and `currentProxy` is only set inside
  `parseStreamUrl()`. So "wait for connection *before* parse" can never succeed; the wait has to come
  after. `localUrlFor()` now parses first, then polls `isConnected()` for 10 s, and **returns null when it
  never connects**, so the player goes straight to the direct URL instead of sitting on a black screen for
  the 30 s watchdog (`sports: p2p could not proxy the feed, playing direct`).
* `initInternal()` builds the local server, the NAT/STUN timer (hence the `stun.swarmcloud.org` lookups —
  normal) and `M3u8Proxy`; `LibDC.initialize()` + a `>= 1.0.232` version check gate everything, and our APK
  does ship `lib/arm64-v8a/libdatachannel_wrapper.so` (5 265 120 B, same size as RBTV+'s).

Measured after all of that, on the OnePlus:

```
p2p: engine started (… signal wss://sg1.openaocommunities.top)
p2p: http://ts77.3xstm2.one/super/3x_892702.m3u8 -> http://127.0.0.1:35639/super/3x_892702.m3u8
p2p: proxy connected=false after 10033ms
sports: p2p could not proxy the feed, playing direct
```

**Still no connection to the tracker.** The next instrument to build is a `P2P_SELFTEST` dart-define that
starts the engine at launch, calls `parseStreamUrl` on a known `/super/` URL, and logs `isConnected()` /
`getPeerId()` / the SDK's own log for 30 s — driving this through sports-screen taps wastes a minute per
attempt and the taps are not reliably landing.

### 12.8.1 The self-test hook, and what it measured

`--dart-define=P2P_SELFTEST=true` (`lib/dev/p2p_selftest.dart`) starts the engine 3 s after launch,
parses `P2P_SELFTEST_URL` (default the boxing `/super/` feed) and logs connection state, peers and what the
local proxy answers — no UI taps, no ads, one repeatable measurement:

```
P2P SELFTEST start: url=http://ts77.3xstm2.one/super/3x_892702.m3u8 token=wMbDNH14R
                    announce=https://vip1.openaocommunities.top/v1 signal=wss://sg1.openaocommunities.top
P2P SELFTEST engine=true
P2P SELFTEST local=null                       <- parse ok, proxy never connected within 10 s
P2P SELFTEST t=3s … t=24s  connected=false peers=0 p2p=0 cdn=0     (unchanged for 24 s)
```

Meanwhile a 1.5 s socket sample of the app over the same 45 s saw only unrelated traffic (DDoS-Guard,
`2600:1901:*`, the app's own API calls): **no connection to the announce host, the signal host, or the
CDN**, and no attempt that looks like a tracker handshake.

So with the token, announce, a single-wss `signalConfig`, `sharePlaylist: true`, the iframe referer/origin
headers and `LibDC` all in place, the engine still never leaves the disconnected state. The SDK's own
persistent log does not appear anywhere we can read (`files/`, `cache/`, external files — all checked), so
the next step is a **controlled announce**: run a listener on the PC, build with
`--dart-define=P2P_ANNOUNCE=http://<pc>:8099/v1` and `--dart-define=P2P_SIGNAL=ws://<pc>:8099`, and see
whether the engine connects to it at all. If it does, the config is honoured and the real announce is
blocked; if it does not, the SDK is ignoring the config (or the engine is disabled at a lower level) and the
question becomes which `P2pConfig.Builder` field actually gates it.

### 12.8.2 Controlled announce: the engine never even knocks

`tool/p2p_listen.py 8099` is a dumb TCP logger. Reached from the phone through
`adb reverse tcp:8099 tcp:8099` (the PC's inbound port is Windows-Firewall blocked; the reverse tunnel is
not, and `nc 127.0.0.1 8099` from the phone arrives — proven in the log). Built with
`--dart-define=P2P_ANNOUNCE=http://127.0.0.1:8099/v1 --dart-define=P2P_SIGNAL=ws://127.0.0.1:8099`:

```
listener log, 40 s while the engine was running:  (nothing)
P2P SELFTEST start: announce=http://127.0.0.1:8099/v1 signal=ws://127.0.0.1:8099
P2P SELFTEST engine=true
P2P SELFTEST local=null
P2P SELFTEST t=3…24s connected=false peers=0 p2p=0 cdn=0
```

**The engine makes no connection to a configured announce that is definitely reachable.** So the config is
not the problem any more — the SDK never starts its tracker join in our build.

Two more things were ruled out the same way:

* it is **not** `/super/`-specific: the same self-test against a `/hedy/` playlist that answers `200`
  (`http://play.10xstm2.top/hedy/sx_896117/index.m3u8`) behaves identically;
* it is **not** the `restartP2p` ordering: `P2pEngine.parseStreamUrl` calls `restartP2p(id)` before it
  assigns `currentProxy`, and `restartP2p` returns false while that field is null — but a second parse (with
  a proxy now present) changes nothing (`pass1 not connected after 6000ms`, `pass2 not connected after
  6000ms`). `localUrlFor()` keeps the two passes since the bytecode justifies them; they are harmless.

Remaining hypotheses, in order of plausibility, for the next session:

1. **the tracker join is lazy** — it may start on the *first request* to the local proxy URL
   (`M3u8Proxy` fetches the playlist, then joins). Our self-test returns early when `isConnected()` is
   false, so that request is only ever made by the player; when mpv makes it, the proxy answers an error in
   ~130 ms. Try: request the local URL unconditionally (even when the flag is false) and watch for the
   knock on the listener + the proxy's real status code.
2. **their engine is long-lived** — RBTV+ starts it at app start and it is `init`-ed once per process
   (`P2pEngine.init` logs "Do not repeat initialization"). We init per play; a second init is a no-op and
   the first may have raced with the network. Try starting it from `main()` and playing minutes later.
3. **`PlayerInteractor` / `onBufferedDuration`** may be required before the engine considers itself in
   playback (`bufferedDurationGeneratorEnable`).

### 12.8.3 The proxy works; the swarm half does not

Two more self-test runs close the loop:

| URL | proxy answer | `connected` | peers |
| --- | --- | --- | --- |
| `…/hedy/sx_896117/index.m3u8` (stale id) | `400`, 146 B body — an nginx **404** page fetched from the origin | false for 24 s | 0 |
| `https://test-streams.mux.dev/x36xhzz/x36xhzz.m3u8` | **`200`**, 752 B m3u8, twice (86–178 ms) | false for 24 s | 0 |

So the local proxy is a working HTTP proxy — it fetches from the origin and hands the playlist back, including
for a playlist with no RB involvement at all. What never happens is the **tracker/swarm** half: `isConnected()`
stays false and no packet ever goes to a configured announce (see §12.8.2, where the announce pointed at a
listener the phone provably reaches).

That reduces the whole P2P path to one question: **what starts the tracker join in `p2p_engine` 3.14.0?**
From the bytecode, `P2pEngine.parseStreamUrl` calls `restartP2p(id)` *before* assigning `currentProxy`, and
`restartP2p` is `currentProxy?.restartP2p(id) ?: false` — so the first parse cannot start it. Either the
second parse does (it did not — `pass2 not connected after 6000ms`), or something our wrapper never calls is
responsible: the tracker lives in `com.p2pengine.core.tracking.j`, and their app drives the SDK through
`PPManager`/`PPNetInterceptor`, which our plugin wrapper does not reproduce.

Next session should decompile `com.p2pengine.core.tracking.j` + `com.p2pengine.sdk.M3u8Proxy` and find the
call that constructs/joins the tracker (`channelId` in hand), rather than poking the app.

### 12.8.4 Full player-shaped traffic through the proxy — still no tracker

The self-test now walks master → variant → **segment** through the local proxy, exactly the request sequence a
player makes (`AbsProxy` creates the tracker inside
`M3u8Proxy$HttpServer.handleMediaFile`, which JADX could not decompile — 1 415 instructions):

```
request1 200 298ms body=752B                      (master)
hop0     200  39ms type=audio/mpegurl body=3606B  (variant)
hop1     200 237ms type=application/octet-stream   (real .ts, 200 OK)
… connected=false peers=0 p2p=0 cdn=0 for 24 s
```

So: working HTTP proxy at every hop, no tracker join, no peers, no announce traffic, and **no SDK log lines
at all** even after `builder.debug = logEnabled` was added to the vendored plugin (`getDebug()`/`setDebug()`
are separate from `logEnabled()`/`logLevel()` — javap on `P2pConfig$Builder`). `AbsProxy.initTrackerClient`
returns early when `tracker != null || getVideoId() == ""`; our `videoId` is the source URL, so the gate is
inside `handleMediaFile`'s un-decompilable body — that method is the next thing to read with
`--show-bad-code`/dex-level analysis.

Practical state: P2P stays **off by default** and the `/super/` feeds still report
`host refuses this network (403)`. Nothing user-facing regressed — `localUrlFor()` now gives up in ≤6 s
instead of the old 30 s watchdog when the swarm is not reachable.

### 12.8.5 The gate, read out of the dex: the tracker only starts **after** segments have been served

`jadx --show-bad-code` finally decompiled `M3u8Proxy$HttpServer.handleMediaFile`, and the tracker creation is
guarded by three conditions:

```java
if (getMediaRequestCount() >= getConfig().getStartFromSegmentOffset()
        && this.tracker == null
        && getConfig().isP2pEnabled()) {
    synchronized (com.p2pengine.core.tracking.j.class) {
        initTrackerClient(this.multiBitrate, isLive());
    }
}
```

and anything that is not a segment already in `segmentMapVod` / `segmentMapLive` returns earlier through
`handleOtherFile` ("playlistSeg null fallback to handleOtherFile"), so the block is never reached for a
request the proxy did not parse out of a playlist it served.

That is the whole story of every device run so far:

* the engine is a **segment-prefetch accelerator**, not a bootstrap: it joins the swarm only after it has
  already pulled segments from the CDN over plain HTTP;
* `startFromSegmentOffset` was therefore tested at **0** (added to the vendored plugin + `P2pEngineService`,
  it was not even exposed before) and the self-test still ends `connected=false peers=0` — because for the
  media we care about the preceding segment fetch is exactly what answers `401`/`403`;
* for `/super/` the playlist itself 403s, so `mediaRequestCount` never even reaches 1.

**Consequence:** P2P as shipped by this SDK cannot rescue `/hedy/` (401 segments) or `/super/` (403 host).
RBTV+'s playback of those feeds therefore is not "the same URL via the swarm" — it must get its
playlist/segments through something else entirely (a server-side proxy, or an authorised path inside their
API). §12's original verdict stands, and the swarm section of the sheet is correctly honest.

## 12.9 SOLVED — `/super/` feeds play (2026-10-25, rooted Realme)

The 403 was never geo-blocking, never the swarm, never missing headers on the raw host. RBTV+ never
requests the raw `/super/` URL at all. It **signs** it and sends it to a rotating Cloudflare front, and
the segments then come from a per-segment front disclosed inside the playlist. Recovered from the app's
own caches (root) + jadx, then reproduced from the PC and confirmed with real `video/mp2t` bytes.

### The chain

1. **`rb-session`** — `GET /api/stream/detail?…` returns the response header `rb-session`
   (`MatchRepository.getStreamDetail`, `Constants.HEADERS.KEY_RB_SESSION = "rb-session"`).
   Decrypting a token shows it carries `<uuid>-<client-public-ip>-<epoch>asid<id>`, e.g.
   `93ad4dae-b8a3-482b-b4bd-4c964f983e35-103.3.220.90-1792896941asid139994` — so it is **IP-bound and
   time-bound**: mint it on the device, immediately, or it is useless.
2. **Token** — `UrlTools.encodeStreamTokenA`: `AES/CTR/NoPadding`, key `a7981cc9eb2f4d19dcfea57b101ecd89`,
   iv `8017d3a8f1400d2f`, Base64 (NO_WRAP), `Uri.encode`, plus a trailing `a`. Implemented in
   `lib/services/sports/rblive_sign.dart`; `test/rblive_sign_test.dart` pins the exact byte string the app
   produced on the phone.
3. **Signed playlist** —
   `https://<front>/token-<token>/cfall/s2001/v3b/<blob>/super/3x_<id>.m3u8`
   where `<blob>` is the app constant `33624q9snUE0pQbiY3EmAmphZ3umqT0lYz9hMD%3D%3D` and `<front>` is one of
   the Cloudflare fronts the app health-checks with `GET /cgi-trace` (live example
   `fhlsport550.tbak163cluk.xyz`, which answers `200` + `1`). **Verified: `200`, `#EXTM3U`.**
4. **Segments are CSL-encoded.** Playlist entries look like
   `sg-tsv7.3xstm2.one_3x_896423-1792911653885.json?_ver=…&_ctump=…&_ctuph=…&_ctutt=…&_s1=…`.
   `CdnSmartLinkManager.getCslSegment` + `RBCrypto.bruDecode` decode them:
   `bruDecode(s) = Base64(rot13(URLDecode(s.substring(8))))`, giving
   `_ctump → "WW:cf@john.cml206vooc.xyz"` (segment front), `_ctuph → "/cfall/s2001/v3b/…"` (segment path),
   `_ctutt → "2.5"` (timeout). Segment URL = `https://<host><path>`. Implemented in
   `lib/services/sports/rblive_csl.dart` + `test/rblive_csl_test.dart` (real captured entry).
5. **Segment headers** — the CSL front rejects anything else with `403 Forbidden (NAR)` (with a wrong
   referer) or `Forbidden (NR)` (no referer). The accepted pair is server-side:
   `p2pConfigV3.basicConfig.rbHeaders` from `/api/common/params` (ROT47-encoded JSON), currently
   `referer: https://teagan01bp.mvksstick9uq6cprotection.cfd/`, `origin: https://taegan01bp…`. With those:
   **`200 video/mp2t`**.

### Measured proof (PC, 2026-10-25 ~14:0x)

```
PLAYLIST 200 text/html bytes=5621            # signed /super/ playlist
CSL -> https://yehudi.cfl202prol.xyz/cfall/s2001/v3b/3qpsn3r4…/super/ts77…-1792911859262.jar?_ver=…&_s1=…
csl+playerHeaders        -> 200 video/mp2t   # real TS packets (G@ … ð.)
csl+token+playerHeaders  -> 200 video/mp2t   # token is not needed on segments
```

### What this means for the app

* `/super/` feeds are playable **without any P2P**, without root on the user's phone, and without the
  ad-gated RBTV+ UI. The P2P path (§12.8) is now redundant for this provider.
* The player cannot fetch CSL segments by itself (the entries are not URLs). The clean shape is a
  **local proxy**: mpv plays `http://127.0.0.1:<port>/live.m3u8`; the proxy fetches the signed playlist,
  rewrites each entry to `/live/<index>`, and on request decodes the CSL target, fetches it with the
  `rbHeaders` pair, and streams the bytes back. That is the same shape as the P2P engine's proxy and needs
  no new native code.
* The `rbHeaders` + blob constants should be fetched from `/api/common/params` and cached (they rotate),
  not hardcoded — hardcoding is only acceptable for the probe scripts.
* `/hedy/` feeds need none of this: they still answer `200` unsigned (their segments are the ones that
  want Basic auth, which is a separate, still-open question).

### 12.9.1 Local proxy — shipped and verified on device

`lib/services/sports/rblive_proxy.dart`:

* `RbLiveParams.load()` — fetches `/api/common/params` (ROT47 JSON), reads
  `common:p2p:v3` → `basicConfig.rbHeaders`, caches 30 min.
* `RbLiveProxy.open(feedUrl)` — signs the feed path, finds a healthy front (seeded with
  `fhlsport550.tbak163cluk.xyz`, grows with every segment's `_ctump`), binds `127.0.0.1:0`, and serves
  `/live.m3u8` (re-fetched per request, entries rewritten to `/live/<id>`) and `/live/<id>` (decoded CSL
  segment, streamed with the `rbHeaders` pair). Old ids are evicted past 400.
* `probeSuperFeed(url, session)` — the honest playability probe the sheet now uses: signed playlist 200
  **and** one decoded segment 200. Everything else returns a short reason string.
* `rewriteLivePlaylist(body, map)` — pure and unit-tested (`test/rblive_proxy_test.dart`).

Wiring: `SportsPlayerScreen` sends `/super/` feeds through the proxy before it would consider P2P;
`RbLiveService._probe` calls `probeSuperFeed` when it is running on the real network (`_liveProbe`, false
under unit tests so fixtures stay in charge). `rb-session` is also sent as a plain header — without it
every front answers 403 even though the token is in the path.

**Device evidence** (Realme `1ef0c21b0013`, debug APK, `--dart-define=RB_SUPER_SELFTEST=true`):

```
RB SELFTEST feed=http://sg-tsv7.3xstm2.one/super/3x_896423.m3u8 sessionLength=70
rbLive proxy: rbHeaders loaded (https://teagan01bp.mvksstick9uq6cprotection.cfd/)
RB SELFTEST probe=PLAYABLE
rbLive proxy: http://127.0.0.1:37405/live.m3u8 -> http://sg-tsv7.3xstm2.one/super/3x_896423.m3u8
              (front fhlsport550.tbak163cluk.xyz)
RB SELFTEST localPlaylist=200 type=application/vnd.apple.mpegurl bytes=394
RB SELFTEST localSegment=200 type=video/mp2t bytes=517940
RB SELFTEST *** MEDIA OK ***
```

Suite: **420 passing, 2 failing** (the unchanged external PlayTorrio tests). `flutter analyze lib`: no
errors.

## 13. streamed.pk — the "sandbox" error, and native playback (2026-10-25)

Symptom: every streamed.pk feed showed `Remove sandbox attributes on the iframe tag` with the UA in
parentheses, in the sports WebView.

### What that message actually is

It is **their catch-all error**, not a sandbox fact. Reproduced in a pristine browser (Playwright, real
Chrome, desktop and mobile UAs, with and without a referer, webdriver hidden) — always the same text and
`0` `<video>` elements. The string is written by their player bundle's `HTMLObjectElement.onerror` path
(`strmd.b-cdn.net/js/bundle-jw.js`); nothing about it is true.

### The real chain (measured)

1. `POST https://embed.st/fetch`, body = protobuf `\n\x05admin\x12 <id>\x1a\x011`, → encrypted blob the page
   decrypts with `lock.wasm` into
   `https://lbNN.strmd.st/secure/<t>/rtmp/stream/<ch>/<n>/playlist.m3u8`.
2. **`strmd.st` fingerprints the TLS client.** The same URL answers `403` to curl, Node and (by the same
   logic) libavformat, and `200 #EXTM3U` only from inside the page. Their player is also broken there: it
   fetches the manifest, never attaches it to the `<video>`, and paints the sandbox text.
3. Segments live on `p16-common-sign.tiktokcdn.com` and are **plain HTTP-reachable** (no fingerprint). They
   are served as `image/webp` — and that is the anti-piracy wrapper:
   `RIFF…WEBP` + a 13-byte `VP8L` decoy + an `EXIF` chunk holding **MPEG-TS**.
   `ffprobe` on the extracted chunk: `h264 1280x720` + `aac`.

So the fix never needed their player, and never needed the sandbox attribute changed.

### Shipped

* `lib/features/player/streamed_embed.dart` — injected before the page's scripts. Hooks `fetch`/`XHR` and
  polls `performance.getEntriesByType('resource')` to catch the minted master, verifies it in-page,
  **wipes the document** (that is where the ad iframes live) and then re-reads the variant playlist every
  3.5 s, posting `{base, body}` to `TMoviesBridge`.
* `lib/services/sports/streamed_proxy.dart` — `StreamedProxy` serves
  `http://127.0.0.1:<port>/live.m3u8` + `/seg/<id>`: each segment is fetched from the TikTok CDN and
  unwrapped by `unwrapTs()` (RIFF → biggest/EXIF chunk → TS), then handed to mpv as `video/mp2t`.
* `SportsPlayerScreen` — `/super/` → `RbLiveProxy`; streamed embed → `StreamedProxy` + a 1×1 invisible
  WebView kept alive only to mint playlists; everything else unchanged. The ad shield still runs during the
  mint phase, and after the takeover there is no ad DOM left at all.
* `AdShield` was **not** weakened. Nothing is unblocked; the page is emptied instead of fought with.
* `--dart-define=OPEN_EMBED=<url>` opens any embed straight in the sports player (debug instrument).

### Device evidence (Realme `1ef0c21b0013`, debug build, feed `ppv-nhl-network/1`)

```
streamed proxy: listening on http://127.0.0.1:37859/live.m3u8
sports bridge: {"action":"streamed","event":"manifest","detail":"https://lb6.strmd.st/secure/…/playlist.m3u8"}
sports bridge: {"action":"streamed","event":"verified","detail":"239"}
streamed proxy: variant 4 seg(s) base=lb6.strmd.st
sports: streamed embed playing natively via http://127.0.0.1:37859/live.m3u8
streamed proxy: variant 4 seg(s) base=lb2.strmd.st      # refreshed every ~7 s
screencap: nonblack 78%   motion 66% between frames 4 s apart
```

Tests: `test/streamed_proxy_test.dart` (4 cases, incl. the odd-size RIFF padding that a hand-built
fixture gets wrong). Suite **424 passing, 2 failing** (the unchanged external PlayTorrio tests).

### Notes / limits

* The playlist URLs are short-lived (`x-expires` on the TikTok segments), which is why the page keeps
  re-reading the variant; the proxy keeps ids stable across refreshes.
* Only the *master/variant* is browser-gated; if that ever changes to segments too, the whole path has to
  move back into the WebView.
* A feed that is off air mints nothing: after 20 s the screen retries once instead of sitting on black.
* Seek works because mpv sees ordinary HLS; `#EXT-X-MEDIA-SEQUENCE` is carried through so the timeline
  stays monotonic.
