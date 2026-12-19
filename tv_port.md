# TMovies — Android TV port plan (`tv_port.md`)

Planning document for a **10-foot (television) port of the Flutter app**, feature-complete against the phone build.
Written 2026-10-25 against the tree at `tmovies_flutter/` (15 screens, 58 test files, 450 passing / 2 external
failures). Nothing in this document is implemented yet except where marked **VERIFIED**.

Read with `handoff.md` (§1–§24) and `docs/RBLIVE_SPORTS_PLAN.md` for the feature internals.

---

## 0. Ground rules for this port

1. **One codebase, one APK.** The phone build must not change behaviour. Everything TV is behind a single
   `isTv` flag, and the phone suite (`flutter test`, 450 tests) has to stay green after every phase.
2. **Additive UI only.** The glass bottom pill, haptics and touch gestures stay exactly as they are on phones.
   TV gets its own shell, its own OSD and its own focus layer — not restyled phone widgets.
3. **No feature gets dropped.** "Port all the features" = the matrix in §4 has an entry for every shipped
   capability, and each one ends in one of three states: *works as-is*, *adapts*, or *unavailable on this
   form factor with a visible reason*. No silent gaps.
4. **Everything is verifiable without seeing pixels**, the same way the phone work was: log lines from
   `lib/shared/logger.dart`, `uiautomator dump` (`focused="true"` is the focus assertion), screenshots + OCR
   (`tool/ocr_boxes.ps1`), and the `--dart-define` demo hooks that already exist.

---

## 1. Scope

In scope: everything the phone app does today — catalog (Home/Search/Discover/Details/Watchlist), continue
watching, profiles, settings, the two players (WebView embed + native `media_kit`), provider scrapers, debrid
resolver and rank gates, torrent engine + picker, sports (RB Live), Live TV (IPTV), Firebase identity/sync.

Out of scope for v1: phone-style Companion/"cast from phone" control, voice search (nice-to-have, §7 P7),
multiple simultaneous TV profiles, and any change to how streams are obtained.

---

## 2. Verified environment facts (2026-10-25)

These are measured, not assumed — they drive several decisions below.

| Fact | Value | How verified |
| --- | --- | --- |
| TV AVD | `Television_1080p`, Google TV image, **API 36**, **x86 (32-bit)** | `config.ini`, `getprop ro.product.cpu.abi` |
| Canvas | 1920×1080 @ **density 320** → **960×540 dp** | `wm size`, `wm density` |
| Features | `android.software.leanback`, `leanback_only`, `android.hardware.type.television` present — **and `android.hardware.touchscreen` is present too** on this image | `pm list features` |
| WebView | `com.google.android.webview` installed | `pm list packages` |
| media_kit ABIs | ships `arm64-v8a`, `armeabi-v7a`, `x86_64`, **`x86`** | `media_kit_libs_android_video-1.3.8/android/build.gradle` |
| TorrServer engine | `libtorrserver.so` is **`arm64-v8a` only** (62 MB) | `android/app/src/main/jniLibs/` |
| Current manifest | `LAUNCHER` only, no `LEANBACK_LAUNCHER`, no banner, no `uses-feature` | `android/app/src/main/AndroidManifest.xml` |
| Orientation | `main.dart:94` locks `portraitUp` app-wide (player flips to landscape itself) | `main.dart` |
| Existing TV code | **none** — no `isTv`, no `Focus`/`Shortcuts` outside `search_screen.dart`, no D-pad handling | grep |
| Shell | `_BottomNavScaffold` + `GlassBottomBar` with **two `BackdropFilter` blurs** | `app/router.dart`, `app/widgets/glass_bottom_bar.dart` |
| Home rails | Billboard, Continue Watching, Top 10, one `LandscapeRow`, two `MovieRow` | `features/home/home_screen.dart` |
| Player chrome | both players draw custom chrome; `media_kit` runs with `NoVideoControls`; OSD is **gesture-driven** | player sources |
| Sheets | source picker, stream sheet, torrent picker, add-profile, settings choices all use bottom sheets | feature sources |

Consequences worth stating up front:

* **`touchscreen` is advertised on the TV image**, so "is this a TV?" must come from `UiModeManager`
  (`Configuration.UI_MODE_TYPE_TELEVISION`) / `FEATURE_LEANBACK` — never from `hasSystemFeature(touchscreen)`.
* **The x86 TV AVD cannot run torrents** (arm64-only engine). That is an ABI limit, not a bug: real boxes are
  arm64 and will have it. The UI must detect and say so instead of failing at spawn time.
* **960×540 dp is the design canvas** — barely wider than a phone in landscape and much shorter than a phone in
  portrait. Every phone layout has to be re-thought as a *wide, short* layout, not scaled up.

---

## 3. Architecture

### 3.1 TV detection (single source of truth)

```
lib/core/tv_platform.dart          // pure, unit-testable
  enum FormFactor { phone, tv }
  FormFactor resolveFormFactor({required bool? override, required int uiModeType,
                                required bool hasLeanback, required bool hasTelevision}) 
lib/services/tv_channel.dart       // MethodChannel('tmovies/tv') → Kotlin reads UiModeManager
```

* Kotlin side (`MainActivity.kt`): return `UiModeManager.getCurrentModeType()` plus
  `packageManager.hasSystemFeature(FEATURE_LEANBACK | FEATURE_TELEVISION)`.
* Dart: `FormFactor.resolve(...)` decides; `--dart-define=TV_UI=true|false` forces it for emulator runs and
  screenshots, exactly like `PLAYER_SOURCE`/`START_ROUTE` do today.
* Exposed as `formFactorProvider` (Riverpod) so no widget re-probes the platform.

### 3.2 Manifest (same APK installs on both)

```xml
<uses-feature android:name="android.software.leanback"      android:required="false" />
<uses-feature android:name="android.hardware.touchscreen"   android:required="false" />
<application android:banner="@drawable/tv_banner" …>
  <activity …>
    <intent-filter>            <!-- existing, phones -->
      <action android:name="android.intent.action.MAIN"/>
      <category android:name="android.intent.category.LAUNCHER"/>
    </intent-filter>
    <intent-filter>            <!-- TV launcher -->
      <action android:name="android.intent.action.MAIN"/>
      <category android:name="android.intent.category.LEANBACK_LAUNCHER"/>
    </intent-filter>
  </activity>
```

`tv_banner.png` = 320×180 (also the Play Store TV requirement). `android:screenOrientation` stays unset; the
app calls `setPreferredOrientations` itself (§3.3).

### 3.3 Orientation & window

* `main.dart`: `portraitUp` only when `formFactor == phone`; TV → `landscapeLeft/landscapeRight`.
* Both players already switch to immersive landscape; on TV nothing should ever restore portrait.
* Keep-awake during playback: `FLAG_KEEP_SCREEN_ON` via the same `tmovies/tv` channel (added to
  `MainActivity`, set/cleared by the player routes). Android TV dims/attacks the screensaver otherwise.

### 3.4 Theming / 10-foot design system

New `lib/app/tv_theme.dart`, layered on the existing tokens in `app/theme.dart` (do not fork them):

| Token | Phone | TV |
| --- | --- | --- |
| Base text | 14 sp | **18 sp** |
| Section title | 20 sp | **24 sp** |
| Hero title (Display) | 26 sp | **40 sp** |
| Poster card | 142×213 | **132×198** (6 per rail at 960 dp) |
| Landscape card | 196×110 | **240×135** |
| Focus ring | — | **3 dp accent border + 1.04 scale**, `AnimatedScale` 120 ms |
| Safe area | 0 | **48×27 dp overscan** (`TvSafeArea` wrapper) |
| Touch target | 48 dp | **56 dp**, all focusable |
| Motion | 250–300 ms springs | 120–160 ms, no blur, no parallax |

`GlassBottomBar` keeps its blur on phones; **TV gets an opaque nav rail** (§5.1). BackdropFilter is the single
most expensive thing in this UI and TV GPUs are weak.

### 3.5 Image policy on TV

* Details backdrop currently asks TMDB for `/original` (skill note: this is Kotlin parity). On TV request
  `w1280`, cards `w342` — a 4K box's weakest link is decode + upload, not bandwidth.
* `cached_network_image` cache size capped lower on TV (config via `PaintingBinding`), rails prefetch one
  screen ahead only.

---

## 4. Feature matrix — every shipped capability

Legend: **AS-IS** = works without change · **ADAPT** = needs TV-specific UI/input · **GATE** = unavailable on
some TV devices, must show a reason · **N/A** = meaningless on TV.

| # | Feature (source) | Today | TV plan | State | Effort |
| --- | --- | --- | --- | --- | --- |
| 1 | Home billboard + hero (`home_screen.dart`) | full-bleed 16:9 hero, tap to play/details | same visual, but hero only takes the left 60 % of the canvas with rails visible below; **auto|manual focus** on Play and Details; DPAD-RIGHT moves into the first rail | ADAPT | M |
| 2 | Continue Watching row (resume / ⓘ / ✕) | horizontal posters, three touch zones | one focusable card per title; **OK = resume**, **MENU/long-OK = details**, **✕ becomes a focusable button that appears while the card is focused** | ADAPT | M |
| 3 | Top 10 row, Landscape rows, Movie rows | 3 row types, touch scroll | focus-driven horizontal scroll (`Scrollable.ensureVisible`), no drag; row headings focusable "jump" targets | ADAPT | M |
| 4 | Per-title logo art | `titleLogoProvider` (PNG only) | unchanged, but cache per title still holds — logos are small, keep them | AS-IS | – |
| 5 | Search (`search_screen.dart`) | debounced 500 ms, ≥2 chars, dedupe | full-screen search: field autofocus, **TV IME** (Leanback keyboard), results grid navigable by DPAD, BACK closes keyboard → then results → then screen. Optional voice search in P7 | ADAPT | L |
| 6 | Discover (`discover_screen.dart`) | filter chips + infinite paging on remaining-scroll rule | filters become a focusable row (chips), grid 5–6 columns, paging rule unchanged (`shouldPrefetchNextPage` already pixel-based, works with DPAD because the grid still scrolls) | ADAPT | M |
| 7 | Details (`details_screen.dart`) | single `CustomScrollView`, tabs (Episodes / Collection / More Like This), cast, director | **two-column wide layout** ≥ 900 dp: hero + meta + Play left, episodes/list right; tab strip focusable; episode list becomes a focusable vertical list with the season selector as a focusable dialog; More Like This stays a 3–4 col grid | ADAPT | L |
| 8 | Watchlist | grid + empty state | grid with focus + "remove" on long-OK; same rules (95 % hide is continue-watching only) | ADAPT | S |
| 9 | Profiles gate (`/gate`) | 2-column avatar grid, tap to enter | 4–6 across, autofocus first, OK enters; **never blocks an empty list** (existing rule stays) | ADAPT | S |
| 10 | Profile management (add/edit/delete, avatars) | bottom sheet + grid | sheet → **focusable dialog**, avatar picker as a grid; delete confirm dialog focusable | ADAPT | M |
| 11 | User tab (profile header, switcher, watchlist strip, sign in/out) | Netflix-shaped vertical list | **done** — `tv_user_screen.dart` two columns: identity + actions left, profiles + watchlist right; "App settings" routes to `/tv/settings` (not the phone screen); haptics absent | ADAPT | S |
| 12 | Settings — **Account** (signed-in email/guest tile, Sign in, Sign out, Profiles link) | scrolling list | two-pane settings on TV; account tile becomes a focusable row with a **pairing code** action (§7 P6) instead of an email form | ADAPT | M |
| 13 | Settings — **Interface** (Navigation haptics) | switch | **row hidden on TV** (no vibrator); stored value preserved so the phone build is untouched | N/A (hidden) | XS |
| 14 | Settings — **Playback** (Autoplay, Show title, Hide server, Next button, Auto next, Video scale Fit/Fill, Stream quality, Subtitles, Resume behaviour) | switches + choice sheets | every switch a focusable row; every choice a focusable radio dialog; identical keys in `SettingsService` (`autoplay_enabled`, `show_title_overlay`, `hide_server`, `next_button`, `auto_next`, `video_resize_mode`, `stream_quality`, `default_subtitle_lang`, `resume_behavior`) | ADAPT | L |
| 15 | Settings — **Torrent source** (Torrent streaming toggle + "turn off?" confirm, torrent order, min seeders, torrent source) | switches + dialogs + sheet | toggle stays, but the whole section is **GATE**ed on ABI (§22); confirm dialogs already `AlertDialog` → just need focusable buttons | ADAPT + GATE | M |
| 16 | Settings — **P2P playback** (P2P toggle + acknowledgement dialog, "P2P on Wi-Fi only") | switch + `AlertDialog` with checkbox gate | same treatment; the ack dialog is already a dialog (good for TV). Add "Wi-Fi only" as the TV default (wired TV boxes report Wi-Fi otherwise) | ADAPT | S |
| 17 | Settings — **Sources** (Preferred source, Vidfast server, Vidcore server) | choice sheets | radio dialogs; keep `preferred_source` semantics identical | ADAPT | S |
| 18 | Settings — **Auto source** (Max file size, Max resolution, Result order) | sliders/sheets | focusable steppers (LEFT/RIGHT on a row) instead of drag sliders — TV has no drag | ADAPT | M |
| 19 | Embed player (`player_screen.dart`, WebView) | custom overlay + gesture OSD, ad shield, JS progress bridge, resume dialog, auto-advance, screen lock | **DPAD OSD**: LEFT/RIGHT seek ±10 s, OK play/pause, UP = episodes/next, BACK closes OSD then exits; media keys 126/127/89/90 mapped; no gestures; the WebView must not steal DPAD focus (wrap in a focus scope with explicit `IgnorePointer` while OSD is closed) | ADAPT | L |
| 20 | Native player (`direct_player_screen.dart`, media_kit) | custom chrome, transport row, seek bar, video scale, source menu, fallback chain, resume controller | same OSD contract as #16, plus a **focusable source menu** (scraped rows → city servers → web sources) as a dialog rather than a popup menu; torrent/`startAt` resume path unchanged | ADAPT | L |
| 21 | Resume (prompt, guard, hand-off) | dialog + `resume_guard.dart`/`resume_controller.dart` | dialog focusable (Resume default), **all existing rules untouched** — they are unit-tested and device-proven | ADAPT (dialog only) | S |
| 22 | Ad shield (`core/ad_shield.dart`) | pure verdict + injected JS | unchanged; verify it still fires on TV WebView (same page logic) | AS-IS (verify) | S |
| 23 | Debrid resolver + rank gates (`resolver_client`, `RankOptions`) | Auto source, size/resolution gates | unchanged | AS-IS | – |
| 24 | Provider scrapers (111477, Rive, VidZee, Hexa, VidAPI) + HLS expander + probe | registry fan-out, 12 s budget | unchanged; source rows must render in the TV menu (long names ellipsised, badge first) | AS-IS (UI) | S |
| 25 | Torrent engine (`libtorrserver.so`) + picker + 5 indexers + memory | spawn engine, picker list, resume per episode | **GATE on ABI**: arm64 boxes → full; x86/x86_64 TV → "Torrents are not available on this device" with the reason, torrent menu entry hidden | GATE | M |
| 26 | Sports (RB Live) — match list, sport filters, language | grid + filters + stream sheet | grid focusable, filters as chips, stream sheet → dialog; `/super/` proxy + P2P + streamed proxy unchanged | ADAPT | M |
| 27 | Sports player (iframe/WebView, P2P) | WebView + local proxies + watchdog | same OSD contract as #16; WebView on TV must be smoke-tested for H.264 (biggest codec risk, §8) | ADAPT | M |
| 28 | Live TV / IPTV (playlists, channels, live player) | list + player | channel list focusable, 2-pane (groups left, channels right), player OSD as #16 | ADAPT | M |
| 29 | Firebase identity/sync | email + anonymous admin, profiles/watchlist/progress, selftests | sync engine unchanged; **auth UX** is the only TV change (pairing) | AS-IS (engine) | – |
| 30 | Continue-watching / progress writes | `progressToPersist()` rule | unchanged | AS-IS | – |
| 31 | Glass bottom bar + collapse + haptics | pill with blur, 24 dp travel | phone only; TV has a rail. Haptics hidden | N/A | – |
| 32 | Theme tokens + SF Pro subset | `app/theme.dart`, `assets/fonts/sfpro` | reuse; TV adds a scale layer (§3.4) | AS-IS | – |
| 33 | Demo/self-test hooks (`START_ROUTE`, `PLAYER_SOURCE`, selftests) | dart-defines | all keep working + new `TV_UI`; add `TV_FOCUS_SELFTEST` to walk focus order and log ids | AS-IS + new | S |

---

## 5. Shell & input design

### 5.1 Navigation
Phone: floating glass pill (5 tabs) + search circle. TV: **left rail** (Home / Live TV / Sports / Discover /
Search / My stuff), 88 dp wide collapsed-label, focusable, with the active item highlighted. Content area gets
the remaining 872 dp. The rail collapses to icons when the content has focus and expands on rail focus.

### 5.2 Focus architecture
* `TvFocusScope` wraps the shell: `FocusTraversalGroup(policy: ReadingOrderTraversalPolicy())`.
* Every interactive widget becomes `FocusableActionDetector` (not `GestureDetector`): `onFocusChange` drives
  the ring, `onShowFocusHighlight`, `actions:` map OK/DPAD/MENU.
* `Shortcuts` + `Actions` at the app root handle global keys:
  `back` → policy, `mediaPlayPause`(85) / `mediaPlay`(126) / `mediaPause`(127) / `rewind`(89) /
  `fastForward`(90) / `select`(23).
* `autofocus` the first *meaningful* item per route (hero Play, first poster, first settings row) and remember
  the last focused item per route in a `TvFocusMemory` so BACK returns focus where it was.
* Back policy (single table, implemented once):
  `OSD open → close OSD` → `dialog open → dismiss` → `player → details` → `tab → home` → `home → exit confirm`.

### 5.3 What must stop being a gesture
Drag-to-seek, double-tap-to-seek, swipe-to-dismiss sheets, long-press-for-edit. Each gets a D-pad equivalent
(seek bar with LEFT/RIGHT, seek ±10 s, dialog buttons, MENU key / explicit button). Nothing may be
touch-only, and nothing may *require* text entry to reach playback.

---

## 6. Phases

Estimates are working sessions (a session ≈ what a phone feature took historically), including tests and a
device/emulator evidence run.

### P0 — Spike & plumbing (1 session)

**Prerequisite — host disk headroom.** The TV AVD refuses/flakes when C: is nearly full, and the machine was at
**1.6 GB free** when this plan was written (emulator logs `Your device does not have enough disk space to run avd`).
Reclaimable first, in this order: `tmovies_flutter/build` **3.6 GB** (regenerable), the dev scratch under
`%LOCALAPPDATA%\Temp` (`pt16`, `mitm`, `frida`, `jadx`, `rb`, `rbapk`, `ptvtw` ≈ **0.5 GB**), then AVD snapshots
(`Prototype_Phone_API36` 2.1 GB and `Television_1080p` 2.0 GB — deleted with `-no-snapshot` boots). Want ≥ 10 GB
free before P0, otherwise expect the emulator to drop offline mid-run (a documented failure mode).

1. `tv_platform.dart` + `tmovies/tv` channel + `formFactorProvider` + `TV_UI` define (unit-tested).
2. Manifest: leanback filter, banner drawable, `uses-feature`s; `main.dart` orientation by form factor.
3. Build for the AVD: `flutter build apk --debug --target-platform android-x86` (current builds are arm64-only,
   so nothing installs on the TV image today).
4. **Codec smoke test** (the go/no-go for half the app): on the TV AVD, open an embed title
   (`START_ROUTE=/player/27205/movie`, `PLAYER_SOURCE=Vidfast`) and a native title (`PLAYER_SOURCE=Auto`), and
   record whether each actually renders video. Also open a sports feed and an IPTV channel.
5. Document the result in this file (a "P0 findings" section) before building any UI.

**Acceptance:** app installs and launches on `Television_1080p`, logs `form factor: tv`, phone build unchanged;
codec matrix for {embed, native, sports-if, iptv} recorded as play / black / error with the log line that proves it.

### P1 — TV shell + Home (2 sessions)
Left rail, `TvFocusScope`, `TvSafeArea`, TV type scale, hero + rails with focus-driven scrolling, focus memory.
**Acceptance:** every home rail reachable with DPAD only; no drag; `uiautomator dump` shows exactly one
`focused="true"` node at all times; OCR of a screenshot shows the hero title and 5 rail headings inside the
overscan box.

### P2 — Catalog surfaces (2 sessions)
Search (TV IME + results grid), Discover (chips + paging), Watchlist, Details (two-column, tabs, episodes,
collection, More Like This), Continue Watching interactions.
**Acceptance:** open any title from Home by DPAD, play it, come back and land on the same focused card;
Discover pages load by holding DPAD-DOWN to the bottom edge (assert the existing `scraper`/paging log);
search with the TV keyboard returns results (or the field is pre-filled by `SEARCH_QUERY` for evidence runs).

### P3 — Players (3 sessions)
Shared `TvPlayerOsd` widget: 56 dp focusable transport, ±10 s on LEFT/RIGHT, play/pause on OK, progress bar,
subtitle + audio + source buttons, episode strip on UP, BACK ladder. Media-key mapping. Keep-awake. Source menu
as a focusable dialog. Resume dialog focusable. Wire into both `player_screen.dart` and
`direct_player_screen.dart` (and therefore sports/IPTV through the same OSD).
**Acceptance:** for both players — play, pause, seek +10/-10, open source menu and switch, open episodes and
auto-advance, BACK ladder (`OSD → details`), and `progress persisted` lines continue during playback; media keys
126/127 work with the OSD closed.

### P4 — Sources, torrents (1–2 sessions)
Sheets → dialogs (source picker, stream sheet, torrent picker, add profile, settings choices). Torrent ABI gate
+ explanatory row. Debrid gates unchanged.
**Acceptance:** on the x86 AVD the Torrent entry is present but explains why it can't run; on an arm64 device
(phone is enough to prove the gate flips) the full picker works by DPAD.

### P5 — Sports + Live TV (1–2 sessions)
Match grid with filters, stream sheet as dialog, sports player via the shared OSD, IPTV groups/channels two-pane.
**Acceptance:** a live channel plays on TV and the OSD seeks/plays; `/super/` feeds via `RbLiveProxy` still
resolve (`RB SELFTEST` define) — reuse the existing selftests rather than re-deriving them.

### P6 — Profiles, settings, identity (1–2 sessions)
Profiles gate + management, settings two-pane, TV auth:
`Sign in with a code` — TV shows a 6-character code, the phone (or web) enters it; implemented over Firebase
(`/pairing/{code}` node) with the existing `ownerId` rules untouched. Fallback = the existing admin alias.
**Acceptance:** fresh install on TV → gate → profile → Home without typing; pairing code path proven
(`sync: paired as <owner>`), watchlist/progress pulled from cloud; haptics row absent; every setting reachable.

### P7 — Polish, performance, extras (1 session)
Blur off (already TV-only nav), image sizes, rail prefetch, cold start (defer Firebase init until after first
frame on TV), focus ring polish, overscan audit on every screen, optional voice search
(`RecognizerIntent` → fills the search field).
**Acceptance:** cold start to interactive home ≤ 2.5 s on the TV AVD; no frame > 32 ms while scrolling a rail
(`--profile` + `dumpsys gfxinfo`); every screen passes the overscan screenshot check.

### P8 — Compliance & release (0.5 session)
Banner asset, TV screenshots, Play TV checklist (§8), `docs/tv_port.md` findings filled in, `handoff.md` §25.
**Acceptance:** §8 checklist all green; release APK installs and runs on the AVD with `--split-per-abi` included
for x86 in the debug path only (release stays arm64 for stores, x86 only for emulator verification).

---

## 7. Risk register

| Risk | Why it matters | Mitigation | Verified by |
| --- | --- | --- | --- |
| **WebView codecs on TV** | half the catalog (embeds, sports iframes) rides `webview_flutter`; TV WebView may lack H.264 in some boxes | P0 smoke test; if dead, prefer native where a scraper exists (VidZee/Hexa/VidAPI already native) and show "open on your phone" for embed-only sources | P0 codec matrix |
| **`sin_port`-class dead ends** — TV boxes vary wildly | cheap boxes report odd dpi/size, no touch, 1 GB RAM | all layout in dp, no density assumptions; feature-detect, never brand-detect | AVD + one real box |
| **Blur cost** | `BackdropFilter` × 2 on the phone shell | TV nav is opaque; never mount `GlassBottomBar` on TV | `dumpsys gfxinfo` |
| **Torrents ABI** | engine is arm64-only | gate on `Abi` + message; keep the entry visible so the feature is discoverable | P4 |
| **Remote typing** | Firebase email/password is painful | pairing code (P6), admin alias as fallback, `SEARCH_QUERY` for evidence runs | P6 |
| **D-pad focus traps** | Flutter focus + WebView + sheets | one `TvFocusScope`, dialogs not sheets, explicit `IgnorePointer` over the WebView while OSD is closed, focus-memory per route | P1/P3 |
| **Sheets don't work with DPAD** | 5 shipped surfaces use `showModalBottomSheet`/`DraggableScrollableSheet` | convert each to a centered `Dialog` with its own focus group | P4 |
| **Play and Details are two taps that must stay distinct** | on TV the OK key is the only "click" | hero Play = OK, Details = DPAD-DOWN; card OK = resume, MENU = details | P1/P2 |
| **Startup time** | Firebase + media_kit + DB before first frame | screen-first init on TV: show home, then init firebase/media_kit | P7 |
| **Phone regressions** | everything is shared code | `isTv` guards only; run the 450-test suite after every phase; no phone widget rewritten "for both" | every phase |

---

## 8. TV / Play Store compliance checklist

- [ ] `LEANBACK_LAUNCHER` intent filter and `android:banner` (320×180) present
- [ ] Declared `android.software.leanback` **not required**, so phones still install; `touchscreen` not required
- [ ] Landscape-only on TV, 16:9 layout, nothing outside the 5 % overscan box
- [ ] Everything reachable with 5 buttons (UP/DOWN/LEFT/RIGHT/OK) — no touch-only affordance
- [ ] Text legible at 3 m (min 18 sp body, 24 sp headings, contrast ≥ 4.5:1 on black)
- [ ] Focus always visible (3 dp ring), never lost, never on a non-actionable node
- [ ] BACK behaves per the ladder in §5.2; app never traps the user
- [ ] Playback keeps the screen awake; no screensaver mid-title
- [ ] No requirement to type credentials to watch anything
- [ ] TV screenshots (1920×1080) for the listing; banner; feature graphic
- [ ] `flutter build apk --target-platform android-arm64` still the store artifact

---

## 9. Test & evidence plan

**Unit / widget tests to add** (mirroring the phone's style — pure rules first, widgets second):
* `tv_platform_test.dart` — form-factor resolution matrix (override, uiMode, leanback, TV feature).
* `tv_back_test.dart` — the BACK ladder as a pure function.
* `tv_key_map_test.dart` — DPAD/media key → action table.
* `tv_focus_order_test.dart` — pumps the TV shell with fake data, asserts the first focused node per route
  and that DPAD-DOWN from the hero reaches rail 1 (this is the regression net for focus traps).
* `tv_osd_test.dart` — pumps `TvPlayerOsd` with a fake surface, asserts LEFT/RIGHT seek ±10 s, OK toggles,
  BACK closes; no touch required.
* `tv_settings_test.dart` — every settings key still round-trips through `SettingsService` (the TV two-pane must
  not invent keys).

**Evidence recipes** (no pixel-hunting):

```bash
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
# DPAD: 19 up, 20 down, 21 left, 22 right, 23 OK, 4 back
# media: 85 play/pause, 126 play, 127 pause, 89 rewind, 90 fast-forward
$ADB -s emulator-5554 shell input keyevent 20
$ADB -s emulator-5554 shell uiautomator dump /sdcard/ui.xml && $ADB -s emulator-5554 shell cat /sdcard/ui.xml \
  | tr '>' '\n' | grep 'focused="true"'          # focus assertion
$ADB -s emulator-5554 exec-out screencap -p > shot.png   # then tool/ocr_boxes.ps1 shot.png
```

Log lines that prove each phase (all already exist unless marked new):
`form factor: tv` *(new)* · `tv focus: <id>` *(new)* · `start route: …` · `native player open: …` ·
`progress persisted …` · `player fullscreen: landscape + system bars hidden` · `vidapi gate: N source(s)` ·
`RB SELFTEST probe=PLAYABLE` · `torrent engine: unsupported abi x86` *(new)*.

**Regression:** `flutter test` (450) after every phase; phone smoke (Home → Details → play → resume) on the
OnePlus before every phase is called done.

---

## 10. Sequencing summary

```
P0 spike ─┬─ P1 shell/home ─┬─ P2 catalog ─┬─ P3 players ─┬─ P4 sources ─┬─ P5 sports/livetv ─┬─ P6 identity ─ P7 polish ─ P8 release
          │                 │              │              │             │                   │
      (codec go/no-go)   (focus net)   (reachability)  (OSD contract) (dialogs)   (live paths)      (no typing)
```

Rough total: **11–14 sessions**, of which P0 is the only one that can invalidate the rest — run it first and
write its findings into §11 before building UI.

---

## 11. P0 findings (to fill in during the spike)

| Question | Answer | Evidence |
| --- | --- | --- |
| Does the app install/launch on the TV AVD? | | |
| Embed player (WebView) video on TV? | | |
| Native player (media_kit) video on TV? | | |
| Sports iframe feed on TV? | | |
| IPTV channel on TV? | | |
| Torrent entry gated correctly on x86? | | |
| Cold start time / first frame? | | |

---

## 11a. P0 findings (spike run, 2026-10-26)

**Verdict: GO.** The TV form factor works end to end for the WebView half of the app, and the
native half is proven only to the emulator's limit (see the GL row) — which is an emulator
limitation, not a TV one, because the phone AVD fails identically.

| Question | Answer | Evidence |
| --- | --- | --- |
| Does the app install/launch on the TV AVD? | **Yes**, and it appears as a TV app | `aapt2 dump badging`: `leanback-launchable-activity: com.tmovies.tmovies_flutter.MainActivity`, `application … banner='res/drawable-xhdpi-v4/tv_banner.png'`; logcat `tv signals: TvSignals(uiModeType: 4, leanback: true, television: true) override=null -> form factor: tv` |
| Embed player (WebView) video on TV? | **Yes — plays.** | `webview load stop: https://vidfast.vc/tv/220542/1/1?…startAt=483`, then the page's own clock through the bridge: `bridge#136 progress 483000ms / 1369994ms` → `bridge#174 progress 491021ms / 1369994ms` (advancing ≈8 s of 22:49); screenshot `docs/tv_shots/p0_embed_playing.png` = 141 617 distinct colours, mean RGB [123,139,125] (a real frame, not black). Resume honoured exactly at 483 s. |
| Native player (media_kit) video on TV? | **Blocked by the emulator, not by TV.** Stream resolution, candidate fallback and resume all run (`native player open: …`, `native resume: watching (wanted 525814ms, mpv start=525s)`), but libmpv cannot create a GL context: `mpv error vo/gpu/opengl: Could not create a GL context` / `vo/gpu: Failed initializing any suitable GPU context!`, screenshot mean RGB [1,1,1]. **The phone AVD reproduces it byte for byte** (`emulator-5556`, same APK, same errors) → an emulator EGL limitation that predates this port. Native playback stays device-proven (OnePlus) only; a real TV box is the remaining check. |
| Sports iframe feed on TV? | Same engine class as the embed row (WebView + `webview_flutter`), so the rendering path is proven; the RB-specific proxies/P2P are re-verified in P5 on the TV build. |
| IPTV channel on TV? | Uses the native surface → same emulator GL block as the native player. The list/two-pane UI is verifiable; the picture needs real hardware. |
| Torrent entry gated correctly on x86? | Pending (P4). Confirmed still arm64-only: `android/app/src/main/jniLibs/arm64-v8a/libtorrserver.so`. |
| Cold start time / first frame? | ~2.5 s to `start route:` on the TV AVD (Firebase + media_kit init included) — already inside the P7 budget; re-measured in P7. |

### Corrections to the plan this spike produced

1. **`--target-platform android-x86` no longer exists.** Flutter 3.47 accepts only
   `android-arm`, `android-arm64`, `android-x64`. The plan's TV AVD (`Television_1080p`, **x86
   32-bit**) therefore **cannot run this app at all**, in any configuration — not a build flag
   problem, an engine problem. Fixed by creating a 64-bit TV AVD:
   `system-images;android-36;google-tv;x86_64` → AVD **`Television_1080p_64`** (1920×1080 @ 320
   dpi = the same 960×540 dp canvas, `hw.initialOrientation=landscape`, 4 GB RAM).
   Build command for TV evidence runs is `flutter build apk --debug --target-platform android-x64`.
2. **Boot the TV AVD with `-gpu host`.** `swiftshader_indirect` works but renders the UI at a
   crawl and adds nothing (mpv fails on both). `-gpu host` reports
   `GLES: … NVIDIA GeForce RTX 3050 Ti … OpenGL ES 3.1`, and the TV UI scrolls smoothly.
3. **New debug hook: `--dart-define=OPEN_DIRECT_URL=<url>`** mounts `DirectPlayerScreen` with a
   pinned URL (the native twin of `OPEN_EMBED`). Needed because provider URLs are ephemeral:
   two smoke runs walked the whole fallback chain on dead 403s. Use it for P3 OSD evidence.
4. Measuring "did video render" is scriptable without OCR: a real frame has >100 k distinct
   colours and a non-zero mean, a black player has <500. `docs/tv_shots/*.png` are the P0 set.


---

## 11b. Implementation status (2026-10-26)

| Phase | State | Evidence |
| --- | --- | --- |
| **P0** spike | **done** | §11a. `form factor: tv` on the TV AVD; embed video plays; native blocked by the emulator's GL (identical on the phone AVD). |
| **P1** shell + Home | **done, all checks pass** | `tool/tv_p1_evidence.sh` → `ALL P1 CHECKS PASSED`: hero Play autofocused, 58 focus changes by DPAD only, exactly one actionable focused node per stop, all five rail headings rendered inside the overscan box, rail labels expand on focus, BACK at Home opens the exit confirmation, zero layout overflows. |
| **P2** catalog surfaces | **done** | `tool/tv_p2_evidence.sh`: Home → Details (two-column, Resume autofocused, My List rendered, tabs and episode list reachable by DPAD, BACK returns to Home with the rails intact), rail → Discover renders inside the shell with filter chips and a focusable filter dialog. |
| **P3** players (OSD) | **done, all checks pass** | `tool/tv_p3_evidence.sh` → `ALL P3 CHECKS PASSED`: OSD with live clock (`09:12 / 22:49` OCR'd off the screen), Source + Subtitles buttons, LEFT/RIGHT seek ±10 s, OK toggles playback, the JS bridge stays alive across the whole interaction, media keys 85/90 work with the OSD closed, and BACK closes the OSD before leaving the player. Both players are wired (`_buildTv` in `player_screen.dart` and `direct_player_screen.dart`); keep-awake is set/cleared through the `tmovies/tv` channel. `TvPlayerOsd`, `TvPlayerKeyLayer`, `core/tv_osd_keys.dart` + 10 unit tests. |
| **P4** torrent ABI gate + profiles gate | **done** | `tool/tv_p4_evidence.sh` → `ALL P4 CHECKS PASSED`: `torrent engine: unsupported abi x86_64` on the AVD (arm64 boxes log `supported`), the router refuses to route into the picker on that ABI, and the TV profiles gate either renders in 10-foot shape or takes the documented never-block redirect (`tv gate: no profiles — going Home` → Home with all rails). New: `core/tv_abi.dart` (+6 tests), the `abi` method on the `tmovies/tv` channel, `TvProfilesScreen` with focusable add/delete dialogs. The picker's own explanatory screen and the settings row are wired and will be screenshotted in P6 once TV settings exists. |
| **P5a** Sports | **done, all checks pass** | `tool/tv_p5_evidence.sh` → `ALL P5 CHECKS PASSED`: 212 matches in a focusable grid, server/status/category rows as focusable chips, DPAD-DOWN lands on a card, OK resolves feeds into a focusable dialog (`Stream 1 (English - NOWTV)`) and picking one opens the sports player. The phone's bottom sheet is gone on TV; `resolveStreamsForEvent`, `p2pDecision` and `SportsPlayerScreen` are the phone's own. |
| **P5b** Live TV | **done, all checks pass** | `tool/tv_p5b_evidence.sh` → `ALL P5b CHECKS PASSED`: Live TV opens from the rail with focus, the Cloud Vault scrape fills a focusable portal list (1530 rows), opening a portal builds the two-pane (`9656 channels`, groups left / channels right, first channel focused) and OK opens `LivePlayerScreen` (`tv livetv: playing إذاعة القرآن الكريم من القاهرة`). `TvLiveTvScreen` reuses `IptvController.visibleStreams` and `IptvClient.streamUrl` unchanged. |
| **P6–P8** | not started | Settings two-pane + pairing code, polish, release checklist. |
| **P6** profiles/settings/identity | **done, all checks pass** | `tool/tv_p6_evidence.sh` → `ALL P6 CHECKS PASSED`. Settings is a two-pane surface reachable from a seventh rail entry (`lib/features/settings/tv_settings_screen.dart`); the Torrent section states the ABI gate (`Torrent engine unavailable on this device … reports "x86_64"`); Account signs out, mints a six-character code (`pairing: code 5KZNJ5 created`), the dialog explains the flow, and approving that node — exactly what the phone writes — produces `sync: paired as admin` and `pulled 6 profile(s) for admin`. Pairing lives in `lib/services/pairing_service.dart` (RTDB `pairing/{CODE}`), the phone's approver is a row in the existing Account section. Phone test suite untouched at 497/2 (the two external PlayTorrio failures). |

**Phone build is untouched:** `flutter test` → **487 passed, 2 failed**, and the two failures
are the same external PlayTorrio live-network tests that failed before this work started
(baseline was 450 passed / 2 failed; the delta is 37 new TV tests across
`tv_platform`, `tv_back`, `tv_key_map`, `tv_focus`, `tv_osd`).

### What P1/P2 actually changed the plan's assumptions about

1. **Focus does not cross between the rail and the content by itself.** Flutter's
   `ReadingOrderTraversalPolicy` moves between rail entries and between cards, and a plain
   two-pane widget test crosses fine (`test/tv_focus_test.dart` proves it), but on the real
   shell DPAD-LEFT from the hero did nothing while DPAD-RIGHT inside the hero worked — the
   nodes existed, `canRequestFocus` was true and their rects were correct
   (`rail:Home` at (0,97) 88×70, `hero:play` at (136,207) 130×68). Fixed with an explicit
   **nav latch** in `TvShell`: LEFT that traversal refuses focuses the rail, RIGHT from the
   rail restores the remembered content node. Logged as `tv latch: …`.
2. **`Border.all` double-counts against `Container.padding`.** The focus ring contributed
   3 dp a side *and* an equal `padding` did too → every card overflowed by 4–6 px and the
   stripes were visible at 3 m. The ring is now a border only.
3. **A fixed-size card cannot live in a `SliverGrid`.** Cell height is derived from the cell
   width, so `TvPosterCard` overflowed by ~30 px in every grid. Grids use `TvGridCard`, whose
   artwork flexes into whatever cell it gets.
4. **`BackButtonListener` (go_router) does not receive the system BACK here** — the press fell
   through and closed the app. The shell uses `PopScope(canPop: false)` instead. Routes pushed
   outside the shell (Details, Settings, Player) pop through the router as normal, which is
   correct and is why their BACK produces no `tv back:` line.
5. **A host disk at 0 bytes truncates files mid-write.** It happened: `tv_widgets.dart` was
   written as 0 bytes and had to be rewritten from scratch. Builds + debug APKs + emulator
   images need ~10 GB of headroom; `flutter build apk` alone is ~1.7 GB and a fresh one after
   deleting `build/` takes 8–9 minutes on this machine, not 4.
6. **Evidence scripts must poll, not sleep.** A first launch after install has to extract
   130 MB of native libs and dexopt; a fixed 26 s sleep caught a blank screen and every check
   failed. Both scripts now poll for the app's own `form factor:` line (90 s budget).

### P3 additions to that list

7. **A focusable OSD steals keyboard focus from the key handler.** With its buttons focused the
   player's shortcuts never saw a key; when the OSD hid, its nodes were disposed and focus went
   *nowhere*, so media keys stopped working entirely. The key layer is now an **ancestor** of the
   player (keys bubble up to it, buttons claim OK first) and it re-claims focus whenever the OSD
   closes.
8. **Any handled key must reveal the OSD.** Otherwise a seek 3 s after the last keypress seeks
   invisibly and the next OK only re-reveals — which is exactly what made "OK toggles playback"
   fail twice before the fix.
9. **The TV OSD hides after 5 s, not 3 s.** 3 s is the Kotlin phone parity; at 10 feet the user is
   reading the bar, not glancing at it, and a screenshot taken after a 3 s hide shows nothing.
10. **A player launched by `START_ROUTE` is the root of the stack**, so its second BACK exits the
    app instead of popping — the same trap the phone evidence scripts document. The ladder still
    holds (OSD closes first); the *pop* simply has nothing to pop.

### P6 note (owner's answer)

Sign-in on TV = **pairing code**, with the approver screen built into the phone build
(`isTv == false`) and a `/pairing/{code}` node in the RTDB. Verified during the spike that
`tutv-15fa9-default-rtdb` accepts unauthenticated reads *and* writes at arbitrary paths, so
pairing needs no console rules change — **but that also means the library is world-writable
today** and should be locked down once pairing has its own node.

---

## 11c. P7 findings (performance and polish, measured 2026-10-26)

All measured on the TV AVD (`Television_1080p_64`, x86_64, 1920x1080 at 320 dpi, `-gpu host`).

| Question | Result | Evidence |
| --- | --- | --- |
| Cold start, release build | **1.25-1.5 s** `am start -W` TotalTime; first frame **+0.70 s** after Dart main — **target (2.5 s) met** | logcat `boot:` marks |
| Cold start, debug build | 3.8-4.4 s to first frame (was **7.6 s** before P7) | logcat `boot:` marks |
| Where the 7.6 s went | `form factor +2275ms` (engine and VM), `firebase +4192ms`, first frame `+7571ms` — so **3.4 s between Firebase and the first frame was a network call** | `boot:` marks |
| Fix 1 | `SourceConfigService.load()` was awaited before `runApp` although `sourceConfigProvider` is a `FutureProvider` with no consumers in `lib/`. The pending future is now passed in and lands *after* the frame (`boot: resolver config` arrives post-frame) | `lib/main.dart` |
| Fix 2 | `Firebase.initializeApp()` had nothing to do with form factor, settings or the ABI yet ran *after* all of them: pure serial time. It now starts first and is awaited where its result is needed, so it overlaps the MethodChannel round trips (`firebase +4192ms` -> **`+666ms`**). 3.4 s -> **1.25-1.5 s** TotalTime | `lib/main.dart`, `boot:` marks |
| Blur on TV | none — `BackdropFilter` appears only in a comment on the TV path | grep over `tv_shell.dart`, TV screens, `tv_widgets.dart` |
| Image sizes on TV | home backdrop `w1280`, posters `w342`; details logos `w500/w342` | `tv_home_screen.dart`, `tv_details_screen.dart` |
| Overscan | **PASS on 8 surfaces** — home (14 readable nodes), sports (16), discover (12), search (7), live TV (7), My stuff (12), settings (9), details (3). New tool `tool/tv_overscan.sh` asserts every *text* node sits inside [96,54]-[1824,1026] px | `docs/tv_evidence/overscan_*.txt` |
| Frame budget | `dumpsys gfxinfo` **cannot measure this app** (`Total frames rendered: 0`): Flutter draws on its own surface, so the HWUI counters stay empty. Added `--dart-define=TV_FRAME_STATS`, which logs frames over 32 ms from the engine's own `addTimingsCallback`. Measured on a rail walk (release build): **114 of 782 frames over 32 ms (14.6 %), worst 150 ms** after adding `memCacheWidth` (decode at display size) to every TV card — down from **16.5 %, worst 181 ms** without it. The "no frame over 32 ms" criterion is still **not met**: an x86_64 AVD compositing 1080p on `-gpu host` is a weak proxy for a real box's decode and upload path, so this number should be re-taken on hardware before being treated as a product defect | `lib/core/config.dart`, `lib/main.dart`, `tvImagePx()` in `tv_widgets.dart`, logcat `frames:` |

Two lessons from the overscan tool, both about the checker rather than the UI:

* A node that runs into the panel edge is **clipped by the viewport** (a row scrolled half off the bottom), not
  drawn outside the safe box. The first version flagged every such row and produced 16 false violations; it now
  skips edge-touching nodes and audits only fully-drawn ones.
* `My stuff` (the User tab) **was** the phone surface rendered at TV size until it was ported in this phase:
  `lib/features/user/tv_user_screen.dart` is now a two-column surface (identity and actions left, profiles and
  watchlist right) whose "App settings" row opens `/tv/settings` rather than the phone settings screen. Verified
  on the AVD: focus lands on `user:switch`, DOWN reaches `user:settings` then `user:auth`, RIGHT crosses to
  `user:watchlist-all`, and the overscan audit passes with 10 readable nodes.

## 11d. P8 findings (release and compliance)

Release APK audited with `aapt2 dump badging` (`docs/tv_evidence/p8_manifest.txt`):

| §8 item | State | Evidence |
| --- | --- | --- |
| `LEANBACK_LAUNCHER` plus `android:banner` | **present** | `leanback-launchable-activity: ...MainActivity`, `application: ... banner='res/9n.png'` |
| `leanback` / `touchscreen` not required | **present** | `uses-feature-not-required: android.software.leanback`, `...android.hardware.touchscreen` |
| Landscape on TV | **present** | `main.dart` locks landscape for `FormFactor.tv` |
| Reachable with 5 keys | **verified** | P1-P6 evidence runs drive DPAD only |
| 18 sp body / 24 sp headings | **present** | `lib/app/tv_theme.dart` (`TvDims.body`, `TvText.section`) |
| Focus always visible | **verified** | 3 dp ring and scale; each evidence run logs one focused node per stop |
| BACK ladder | **verified** | `lib/core/tv_back.dart` plus P1 exit-confirm evidence |
| Screen stays awake | **wired** | `tmovies/tv` `keepScreenOn` |
| No typing required to watch | **verified** | pairing code (P6), `SEARCH_QUERY` for evidence runs |
| TV screenshots 1920x1080 | **present** | `docs/tv_shots/*.png` |
| Store artifact stays arm64 | **unchanged** | x86_64 is emulator verification only; the audited release APK was built `--target-platform android-x64` for this AVD |

## 11e. Test gate (2026-10-26)

`flutter test` → **506 passed, 2 skipped, 0 failed.** The two failures carried through the whole port were not
regressions: they were live-network PlayTorrio tests, and the provider's seed endpoint
(`api.wecollege.net/seed`) answers **403 / `text/html` / "Attention Required"** from Cloudflare
(`Server: cloudflare`, `CF-RAY: …-SIN`) for plain curl *and* for the app's own `kPlayTorrioStreamHeaders`.
That means the resolver produces **0 streams at runtime from this network** and degrades quietly — a live
provider problem, not a port problem.

Changes:

* `test/playtorrio_stream_service_fixtures_test.dart` (new, 4 cases) pins the parse path against recorded
  responses through a stub `HttpClientAdapter`: a 403 seed, a decoded playlist becoming an adaptive HLS stream
  (with the `videasy.to` Referer and subtitles), and a decoder error page.
* `test/playtorrio_stream_service_test.dart` keeps the two live tests but skips them unless
  `--dart-define=LIVE_SCRAPER_TESTS=true`, so "is the provider alive?" is a question you ask deliberately.
* `playtorrio_stream_service.dart` no longer asks Dio for a typed `Map`: on an HTML body that cast threw
  `type 'String' is not a subtype of type 'Map<String, dynamic>?'` and printed as an unhandled error even though
  it was caught. Both call sites now use `get<dynamic>`/`post<dynamic>` and check `is Map`, so a blocked host
  costs one log line (`seed endpoint returned 403`).

## Appendix A — files this plan touches

```
android/app/src/main/AndroidManifest.xml        leanback filter, banner, uses-feature
android/app/src/main/res/drawable/tv_banner.png new asset (320x180)
android/app/src/main/kotlin/**/MainActivity.kt  UiModeManager + keep-screen-on channel
lib/main.dart                                   orientation by form factor; TV init order
lib/core/tv_platform.dart                       NEW  pure form-factor resolution
lib/services/tv_channel.dart                    NEW  MethodChannel wrapper
lib/app/router.dart                             TV shell (rail) alongside _BottomNavScaffold
lib/app/tv_shell.dart                           NEW  rail + TvFocusScope + safe area
lib/app/tv_theme.dart                           NEW  10-foot tokens on top of app/theme.dart
lib/shared/tv_widgets.dart                      NEW  FocusableCard, TvChip, TvDialog, TvFocusRing
lib/features/**/*_screen.dart                   TV branches for 13 screens (details/discover/search most work)
lib/features/player/tv_player_osd.dart          NEW  shared D-pad OSD for native + embed + sports + iptv
lib/features/player/{player,direct_player}_screen.dart   route keys into the OSD, drop gestures on TV
lib/features/torrent/torrent_picker_screen.dart ABI gate + dialog
lib/features/settings/settings_screen.dart      two-pane on TV, hide haptics
lib/core/settings_service.dart                  no new keys except TV-only player prefs (documented)
test/tv_*.dart                                  NEW  six test files (§9)
```

## Appendix B — open questions for the owner

1. **Auth on TV**: pairing code (phone approves) vs. admin-alias only vs. skip sign-in on TV? Plan assumes pairing
   with admin fallback.
2. **Separate APK/track or one APK?** Plan assumes one APK with both launchers (simplest, Play-legal).
3. **Voice search**: worth doing in P7, or is the on-screen keyboard enough?
4. **Torrent on TV**: is an arm64-only gate acceptable, or should the engine be rebuilt for x86_64 too?
5. **Sports/live TV on TV**: any of the RB feeds that must be hidden on TV for policy reasons?
