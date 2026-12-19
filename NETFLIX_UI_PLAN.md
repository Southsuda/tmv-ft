# Netflix-style UI for TMovies — plan (no code written yet)

Goal: rebuild the TMovies catalog UI so it reads like the Netflix mobile app, using the
real Netflix app on your phone as the reference — **not** from memory or from marketing shots.

Status: **plan only.** Nothing on your phone has been opened, nothing in `tmovies_flutter/`
has been changed for this work.

---

## 0. Constraints I'm planning around

1. **The playback surface is not ours.** Movies/TV play inside a third-party embed page
   (`vidfast`/`vidcore`) in a WebView. Only *our* overlay (back, title, episode label,
   pickers) can be restyled. Netflix's player chrome cannot be reproduced over someone
   else's page. Everything else (catalog, details, rows, search, nav) is fully ours.
2. **TMDB metadata is thinner than Netflix's.** No per-title logo art, no "New Episodes"
   flags, no age badges like `16+`, no "Because You Watched X" graph. Each Netflix pattern
   needs a substitute — listed per pattern below.
3. **Assets are off-limits.** We match layout, rhythm, palette and hierarchy. We do **not**
   copy the Netflix wordmark/logo, Netflix Sans, or any Netflix artwork.
4. **Reference screenshots will contain your account.** Your profile name/avatar and watch
   history will be visible in captures. They stay local in `tmovies_flutter/docs/`, and I'll
   crop the profile row out of anything I show back to you.
5. **Browsing only, on your Netflix account.** I'll navigate the app read-only. I will not
   add titles to My List, download anything, change profiles/settings, or start playback
   beyond what's needed for one player-overlay capture.

---

## 1. Phase R — build the reference (first execution step, no app changes)

Capture at native 1272×2772 with `adb exec-out screencap`, and dump `uiautomator` XML next
to each shot so I get **exact bounds and text**, not just pixels. Read each shot with
`vision_analyze` so I'm judging the actual layout rather than guessing.

Screens to capture (10):

| # | Netflix screen | What I need from it |
|---|---|---|
| 1 | Home, top | billboard composition, logo placement, Play / More Info buttons, gradient |
| 2 | Home, first rows | row header type scale, tile aspect ratio, gutters, rail spacing |
| 3 | "Top 10" row | numeral treatment, tile size relative to posters |
| 4 | Title detail (top) | backdrop height, title block, red Play + secondary Download, synopsis |
| 5 | Title detail (below fold) | "About" / cast / "More Like This" grid columns |
| 6 | Episodes | season picker, episode row layout, progress bar, durations |
| 7 | Search, idle | search field style, "Top Searches" tile grid |
| 8 | Search, results | result grid vs list, meta line |
| 9 | New & Hot / My Netflix | section headers, badges, list density |
| 10 | Player overlay | control layout, timeline, skip/resume affordances (one capture, audio muted) |

Then measure from the XML + pixels:

- **Palette**: sample the actual PNGs (I can decode them and count/sample colours) →
  background, surface, primary red, text primary/secondary, dividers, progress bars.
- **Type scale**: row title, title block, card title, meta, body, button — in px at 560 dpi,
  converted to dp.
- **Spacing**: screen gutters, rail gaps, card radius, vertical rhythm between rails.
- **Component sizes**: hero height, poster vs landscape tile widths, episode still size,
  button height/radius, bottom-nav height.
- **Motion** (from how it feels + what I can infer): page transition, card press scale.

Deliverable: `docs/netflix-reference/` with the PNGs, the XML dumps, and `design-tokens.md`
(tokens + per-component specs + the TMDB substitutes). You review that before any UI code.

---

## 2. What "similar" means, screen by screen

Current TMovies → Netflix pattern → change:

| Screen (today) | Netflix pattern | Planned change |
|---|---|---|
| Home: logo header, 5-slide hero carousel with meta chips, 4 poster rails | full-bleed billboard, title, **Play** + **More Info**, then large rails | replace carousel with one billboard; rails become a typed row system |
| `MovieRow` (one look: 2:3 posters) | poster rails, landscape rails, Top 10 numerals, continue-watching with progress | introduce row types: `poster`, `landscape`, `top10`, `continue` |
| No equivalent | "Top 10" rail | derive rank from TMDB `popularity` and render big numerals |
| Details: backdrop → title+chips → red Play/outline watchlist → seasons → cast → similar | full-bleed hero, big red Play, secondary icon buttons, About block, "More Like This" grid | re-compose top block; convert similar row → 3-column grid; add secondary icon row |
| Episodes: `ListTile` rows | still + number + title + duration + progress + synopsis | episode cards with still/progress, season picker restyled |
| Search: results as horizontal rows | search field + "Top Searches" landscape grid, results grid | grid results, landscape idle grid |
| Watchlist: 3-col poster grid | "My Netflix" list/grid with continue-watching and downloads | restyle + rename decision (below) |
| Bottom nav: Home / Search / Watchlist (Material `NavigationBar`, glass-ish) | 4 tabs, flat, minimal | flat custom bar; adopt Netflix's tab set or keep ours (decision 2) |
| Theme: dark `#0A0A0B`, red `#E50914`, Outfit | true black `#000`, neutral greys, tighter type | retune tokens; keep red; keep Outfit (Netflix Sans unavailable) |
| Player overlay: back, title, server/subtitle/source menus, debug chip (debug only) | minimal chrome | restyle our overlay only; embed controls stay as-is |

Deliberately **not** copied: Netflix's download flow, profile PIN/lock semantics, "New &
Hot" if we can't source the data, and any branded asset.

---

## 3. Phases after the reference is approved

**P1 — tokens + shell** (low risk, everything inherits it)
Palette/type/spacing/radius constants in `app/theme.dart`; retune text styles. **Keep the current
pill bottom nav as-is** (user's call — do not flatten `GlassBottomBar` or remove its blur). Acceptance: no layout regressions, `flutter
analyze` clean, 96 tests still pass, side-by-side screenshots of Home.

> **P1 status — palette done.** `kBackgroundDark` `#0A0A0B → #000000`, `kBackgroundCard`
> `#141416 → #1C1C1C`, hover `#262626`, `kTextMuted #B3B3B3`, `kTextVeryMuted #8C8C8C`, plus
> `kDivider #333333`, `kChipFill #2A2A2A` and radius tokens (`kRadiusCard 6`, `kRadiusSheet 12`,
> `kRadiusPill 28`) applied to `MovieCard`, the continue-watching card, and both detail-page grids.
> `kNavBackground` untouched — the pill nav is unchanged by request. Verified on the phone: pure
> black page, neutral cards, pill intact, no clipping. Type ramp still Outfit (brand decision).

**P2 — Home + rows** (highest payoff)
Billboard component; typed row system with poster/landscape/top10/continue variants; row
headers sized from the reference; continue-watching with progress + play affordance.
Acceptance: Home renders 5+ rails of at least two types; Top 10 numerals; screenshots
compared against the reference.

> **P2 status — rows done, billboard pending.** `Top10Row` (outlined numeral behind the poster,
> poster covering its right third) and `LandscapeRow` (16:9, 196 dp cards) added to
> `shared/widgets.dart`. Home is now: hero, Continue Watching, **Top 10 Today** (trending, 10),
> **Popular on Netflix** (popularTv, landscape), Top Rated Movies, Action & Adventure — five rails,
> four variants, no duplicate datasets. The old "Popular TV Shows" poster row was folded into the
> landscape row so the same items are not shown twice. Verified on the phone. **The hero/billboard is
> still the original carousel** — full-bleed backdrop + Play/My List is the remaining P2 piece.

**P3 — Details + episodes**
Hero composition, Play/secondary buttons, About block, "More Like This" grid, episode
cards with stills + progress. Acceptance: movie and TV details both match the reference
structure; TV keeps the continuing-episode highlight.

**P4 — Search + Watchlist/My Netflix**
Search field + idle grid + results grid; watchlist restyled to match.

**P5 — Player overlay + motion**
Overlay typography/controls aligned with the reference; fade/scale transitions; remove
leftover Material defaults. Acceptance: play a title end-to-end, overlay behaves, rotate
to landscape and back (existing fullscreen behaviour preserved).

Each phase: `flutter analyze` + `flutter test` + build + run on the emulator, capture, and
hand you a before/after/reference trio so you can judge fidelity. I can measure our own
layout precisely via uiautomator (Flutter semantics are exposed), which makes "the card is
12 dp too wide" a checkable statement rather than an opinion.

---

## 3.5 Per-title logo art — how PlayTorrio gets it, and how we will

### What I found in `playtorrio.apk`

Analysed with the REA toolchain: APK → Flutter AOT (`libapp.so`, 14.1 MB, snapshot
`78da37fe…`, arm64), plus `libtorrserver`/`libmpv` (it's a torrent-streaming client).

**It does not fetch logos from TMDB, and it does not build them itself.** It integrates
**Stremio add-ons** and takes metadata from **Cinemeta** (`https://v3-cinemeta.strem.io`,
plus `com.linvo.cinemeta`, "Under Cinemeta Addon"). Cinemeta's meta JSON carries a `logo`
field, and that field points at **MetaHub**:

```
GET https://v3-cinemeta.strem.io/meta/movie/tt1375666.json
  → meta.logo = https://images.metahub.space/logo/medium/tt1375666/img
  → HTTP 200, image/png, 800×310, colortype 6 (RGBA / transparent), 22,433 B
```

The APK hardcodes the sibling paths (`images.metahub.space/poster/medium/`,
`…/background/medium/`) which is exactly the same scheme — corroboration, not a guess.
Its 100+ other `logo` strings are **IPTV channel logos** (tv-logos on GitHub, Wikipedia
SVGs) for the Live TV rows, not title art. There is no `logo_path`, no
`include_image_language` and no fanart.tv `clearlogo` usage anywhere in the snapshot.

So the mechanism is: **IMDb id → Cinemeta meta → `meta.logo` → MetaHub transparent PNG.**

### What TMovies should do instead

We already hold a TMDB token and TMDB serves logos directly — verified on the app's own token:

| Title | `logos[]` | Examples |
|---|---|---|
| Inception (27205) | **10** | `/iXYh7y0vI1DZR0taTuvrr8PSnOd.png` 4317×461 |
| Game of Thrones (1399) | **14** | `/6pObznbCoxVpY1lPQwJxETd7Phe.png` 2000×938, one `.svg` |
| The Matrix (603) | **17** | `/diwwHcWgTMdb7hXbWVwrRluuoBL.png` 2000×335, some `.svg` |

**Rule (primary → fallback → last resort):**

1. **TMDB `/{movie|tv}/{id}/images?include_image_language=en,null`** → pick from `logos[]`:
   prefer `en`, prefer `.png` (Flutter cannot render SVG without `flutter_svg`), then the
   widest useful aspect (2:1–8:1), then the highest resolution under ~2500 px wide.
   `https://image.tmdb.org/t/p/original{file_path}`.
   Same auth we already have, no new dependency, licensing consistent with the rest of
   the metadata.
2. **Cinemeta/MetaHub** only as a fallback for titles with no usable TMDB logo: TMDB
   `/external_ids` → `imdb_id` → Cinemeta `meta.logo`. Treat it as a third party with no
   SLA (that is exactly why PlayTorrio is fragile here — if MetaHub or Cinemeta changes,
   its title art silently degrades).
3. **Typography** if neither yields a PNG. Never render an empty slot; the text title
   stays as the accessible label regardless.

> **Scope limit (see §3.7):** Netflix's own title pages render the title as **plain text**, not a
> logo. So this applies to **billboard and large hero cards only** — do *not* put logo art in the
> detail-page header.

### Implementation notes

- Fetch logos **once per title**, cache the chosen `file_path` (Drift column or a small
  JSON cache, 30-day TTL). Do not re-request per scroll.
- **Prefetch only the billboard** (5 hero items) at Home load; fetch the rest lazily when
  Details opens. One extra request per title is otherwise wasted.
- Layout on the billboard (323×483 dp card): logo max width **~70 % of card width**, max
  height **~60 dp**, centred above the metadata line; keep a 16 dp gap to the Play button.
  Logos are usually white-on-transparent, so they need no plate — but add a subtle shadow
  or a scrim if the backdrop is bright.
- Logos vary wildly in aspect (143×24 up to 4256×525). Use `BoxFit.contain` inside a
  bounded box, never `cover`, or a wide logo gets cropped.
- Some titles return **black-on-transparent** logos intended for light backgrounds; pick
  the candidate whose average luminance suits the dark UI when more than one exists.
- Cost: ~1 request per title, ~20–40 KB for the chosen `w300`-scale asset; use
  `t/p/w300` rather than `original` for the billboard to keep it cheap.

### Verification for this piece

- Sample 20 popular titles, assert ≥ 80 % have at least one `.png` logo and log the misses.
- Measure billboard first-paint with and without logo prefetch (should stay under the
  current load time + ~150 ms on the emulator).
- Screenshot the billboard for 3 known titles and compare against the Netflix reference.

## 3.6 Player overlay (from the supplied Netflix player captures)

Source: `docs/netflix-reference/{movieplayer,seriesplayer,speed,episodes,subtitile}.png` (converted
from the `.webp` files provided). These are screenshots/photos rather than uiautomator captures, so
the numbers below are **approximate** — marked where they are inferred — unlike the measured
catalog geometry in `docs/netflix-reference/NETFLIX_UI_REFERENCE.md`.

### Movie player

- **Top row** — back arrow left, **movie title centred** ("Get Smart"), one icon right
  (cast/player-type; on the series capture this slot is a **padlock** = screen lock). ~24 dp icons,
  ~16 dp edge insets, white with a soft shadow, no solid bar.
- **Centre** — `↺10` (rewind) ◀ **large play/pause triangle** ▶ `↻10` (forward). Play is the biggest
  element (~72 dp); the skip buttons ~48–56 dp.
- **Scrubber** — a thin (2–3 dp) light track spanning the width, **red circular knob** at the current
  position, **duration on the right** (`1:49:51`), 12 sp. No elapsed-time label on the left.
- **Bottom row** — `Clip` (scissors), `Speed (1x)` (gauge), `Audio & Subtitles` (speech-bubble).
  Icon + small label, evenly spaced, ~10–11 sp labels.

### Series player

Same skeleton, plus episodic context:

- Top-centre becomes **`S1:E1 "Pilot"`** (season/episode + episode title in quotes), not a series name.
- Top-right is a **padlock (screen lock)**.
- Left edge, under the back arrow: a **vertical brightness slider** (sun icon + thin track) — the
  gesture affordance, not a persistent control.
- Bottom row adds **`Episodes`** (stacked-cards icon) and **`Next Ep.`** (skip-next) at the far right:
  `Clip · Speed (1x) · Episodes · Audio & Subtitles · Next Ep.`
- No skip-intro / skip-recap / autoplay-countdown chrome in this capture.

### Speed panel

- **Bottom-anchored horizontal slider**, not a list and not a card: options
  **0.5x · 0.75x · 1x · 1.25x · 1.5x** left→right.
- Selected value gets a **vertical white handle** on the track and a small sublabel beneath —
  `1x` shows **"Normal"**. Cream/off-white filled track up to the handle, translucent grey after it.
- No heading text, no panel background, no checkmarks.

### Episodes panel

- **Full-screen overlay** (not a bottom sheet): near-black background, back arrow left and a rounded
  **"Season 1" chip** with a chevron on the right.
- Rows: **`1. Pilot`** + duration (`44m`) in grey on the same line, a **2–3 line synopsis**, and a
  **16:9 still with rounded corners** (~1/3 row width) with a centred play badge.
- The **currently playing** episode has no play badge — instead a **thin red progress bar along the
  bottom edge of its thumbnail**. Download icon per row.
- Generous row spacing, no dividers.

### Audio & Subtitles panel

- **Full-screen panel**, two columns: **Audio** (left) and **Subtitles** (right), each a scrollable
  list; **checkmark in a left gutter** marks the active choice (no highlight, no radio).
- Bottom-right: **Cancel** and **Apply** pill buttons.
- This panel offers **languages only** — no subtitle size/colour/appearance controls, no preview.

### Feasibility in our app — what the overlay can actually do

Our playback surface is a third-party embed page, but the injected progress script already hooks its
`<video>` element. That means a Netflix-style overlay is **more feasible than the earlier plan
implied**, with a clear line:

| Netflix control | Ours |
|---|---|
| Play / pause | **Yes** — JS `video.paused ? video.play() : video.pause()` |
| ±10 s, scrub to a position | **Yes** — JS `video.currentTime = …` |
| Playback speed | **Yes** — JS `video.playbackRate` (the speed panel becomes functional) |
| Elapsed / duration readout | **Yes** — extend the bridge to report `currentTime`/`duration` on state changes |
| Episodes panel | **Yes** — our TMDB season data + the existing episode logic |
| Next Ep. | **Yes** — `next_episode.dart` already decides this |
| Screen lock | **Yes** — Flutter overlay that absorbs taps, plus a lock toggle |
| Brightness slider | **App-level dimming only** — a black overlay with opacity; changing *system* brightness needs a platform channel and permission. Do the overlay |
| Audio & Subtitles | **Partial** — we can choose *subtitle language* (the embed's `sub=` param) and nothing more: we cannot enumerate its audio tracks, and we cannot restyle its captions |
| Subtitle appearance/size | **No** — the embed renders its own captions |
| Clip | **No** — no equivalent; drop it |
| Skip intro | **No** — no intro timing metadata; the embed's own `skip_intro=true` stays as-is |

Implementation notes:

- Extend the existing bridge with a **command channel** (`play`, `pause`, `seek`, `seekBy`, `rate`) and
  a **state payload** (`currentTime`, `duration`, `paused`, `rate`), reusing
  `core/progress_script.dart` and the `TMoviesBridge` handler — no new plugin.
- Overlay auto-hide 3 s (5 s on Vidsuper, matching today), revealed by tap; drive the scrubber from
  `timeupdate` while visible (1 s cadence is plenty) and keep the existing 10 s persistence cadence.
- The speed panel is a horizontal slider with 5 stops and a "Normal" sublabel at 1x — the JS
  `playbackRate` setter makes this real rather than decorative.
- Keep the existing top bar (source / server / subtitle / source pickers). Netflix has no equivalent;
  ours must not disappear, so lay it out as a second row or fold it into the Audio & Subtitles panel.

### Implemented (§3.6 pass 1)

- **JS control surface** in `core/progress_script.dart`: `window.TMoviesControl.cmd(action, value)`
  for `play` / `pause` / `toggle` / `seek` / `seekBy` / `rate`, plus `state()` and a **1 Hz state
  push** over `TMoviesBridge` (`{action:'state', currentTime, duration, paused, rate}`).
- **Transport overlay** (`_controlsOverlay`): rewind-10 / play-pause / forward-10, a 2 dp rail with a
  red knob and the duration on the right only, and a bottom row with `Speed Nx` (+ `Next Ep.` on
  series). Speed opens a 5-stop strip — `0.5x 0.75x 1x 1.25x 1.5x`, **"Normal" under 1x** — and
  tapping a stop writes `playbackRate`.
- **Screen lock**: a padlock in the top bar; when locked the overlay stops auto-hiding and a
  full-screen opaque layer swallows taps so nothing can pause or scrub by accident.
- **`PLAYER_SOURCE` now wins in `route()`** as well as `initState`, so a build pinned to an embed
  source no longer routes to the native player because the saved setting says `Auto`.

Verified on the OnePlus (release/debug arm64, movie 562):

| Journey | Evidence |
|---|---|
| State channel | overlay's button showed **pause** while playing → `_paused` came from the JS push |
| Play/pause | tapping it logged `control: toggle` |
| Speed | `PLAYER_DEMO=rate` → `control: rate 1.5` then `state: playbackRate now 1.5x` |
| Strip | screenshot reads `0.75x · 1x · 1.25x · 1.5x` with **Normal** beneath 1x |

`PLAYER_DEMO=rate` is the deterministic hook (same pattern as `ADSHIELD_DEMO`): it sets 1.5x six
seconds after the first state push with a real duration, so the path can be proven without guessing
tap coordinates.

**Known gaps, stated plainly:**

- The embed renders **its own** control bar underneath ours (volume, gear, CC, "You're Watching"),
  so both are visible when the overlay is up. Hiding theirs needs per-source CSS injection, which is
  exactly the kind of change that breaks when a host updates.
- Tapping to reveal the overlay still passes through to the WebView, because the `Listener` is
  deliberately passive (a `GestureDetector` there swallows the embed's own buttons — see the skill).
  So the reveal tap can also toggle the embed's controls behind it.
- Episodes and Audio & Subtitles stayed in the top bar; the reference's bottom-row versions were not
  built (no episode sheet in the player yet).

## 3.7 Title pages, tabs and episode lists (from the supplied movie/series captures)

Source: `docs/netflix-reference/{moviepage,series-page,continue-series-page,moviecollection,
moviesmorelikethis,seriesmorelikethos,seriesepisode}.png`. Same caveat as §3.6 — screenshots, so
sizes are approximate, but these seven agree with each other on every shared element, which makes the
pattern reliable even where individual pixels aren't.

### Shared skeleton (movie and series, fresh or in progress)

Top to bottom, all on `#000`, 16 dp side margins:

1. **Back chevron** overlay top-left, ~24 dp, no bar behind it — the hero runs under the status bar.
2. **Hero** — full-bleed 16:9 still, no radius, with a **dark circular mute toggle** (~36 dp) at its
   bottom-right, ~12 dp inset. Movie page: a 2–3 dp red line along the frame's bottom edge (preview
   scrub). Nothing else overlays it.
3. **Title** — see the correction below.
4. **Metadata row** — ~14 sp `#b3b3b3`, ~8–12 dp gaps: year, **`18+` chip** (fill `#2f2f2f`, white
   11 sp, radius 2 dp, ~28×18 dp), then a count (`2h` / `12 Seasons` / `1h 39m`), then the
   **audio/subtitle glyph** (~24 dp outlined rounded rect with two lines).
5. **`Play`** — full width (minus 16 dp), **~48–52 dp tall, radius 4 dp, white fill, black bold
   label (~16 sp) + black triangle**, centred as a pair.
6. **`Download`** — same geometry, fill `#2a2a2a`, white label + tray glyph. **The label is
   contextual**: `Download` on a fresh movie, `Download S1:E1` on a fresh series,
   `Download S2:E5` when in progress.
7. **Synopsis** — 3–4 lines, `#d2d2d2`–`#e5e5e5`, 16 sp, line height ~1.35.
8. **Credits** — `Starring:` grey with names in white and an inline **`more`** link, then
   `Director:` / `Creator:` on a second line, ~13 sp.
9. **Action row** — icon ~26 dp above a 12 sp label. **Movie = 3 columns** (`My List`, `Rate`,
   `Share`); **series = 4 columns**, adding `Download Season 1`. `My List` shows a **checkmark when
   already added**, not a plus.
10. Fixed **floating bottom pill** nav.

### The progress block — only when in progress

The clearest difference between a fresh series page and a continue-watching one is a **block that
only exists in the second case**, sitting between the buttons and the synopsis:

```
S2:E5 "Red Scare"                                    42m
                                                  remaining
▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬▬
```

- Bold white `S2:E5 "Red Scare"` left, **`42m` / `remaining` as two right-aligned grey lines**.
- A **2–3 dp progress track** beneath: dark grey rail, **`#E50914` fill from the left** proportional
  to watched time. No percentage, no timestamps.
- The primary button becomes **`Resume`** (identical white fill — the difference is the word, not the
  styling).

This is a direct match for `continue_watching.dart` + `next_episode.dart`, which already hold
(position, duration, season, episode). Nothing new needs storing to render it.

### Tabs and the red rule

Below the action row: a **1 px `#333` divider** spanning the width, with a **3 dp `#E50914` segment**
flush left above the active tab's label — it doubles as the section rule and the selected-tab
indicator. Labels are **18 sp bold white**; the inactive one is **not dimmed**. Confirmed labels:
`Episodes | More Like This` on a series, `Collection | More Like This` on a movie that belongs to a
collection.

### Episodes tab

- Header row: **`Season 2 ▾` as a dark rounded pill** (`#2a2a2a`, radius ~4 dp) on the left, a grey
  circular `i` at the right.
- Row grid: **~150×84 dp 16:9 still** (sharp corners), **36 dp circle-outline play badge** centred
  over it, **`1. Redemption`** bold white ~17 sp with **`43m`** grey under it, and a **download arrow
  at the far right**.
- **Progress on the thumbnail's bottom edge, 3 dp**: **full-width red = watched**, **partial red ≈
  40 % = in progress**, **absent = unwatched**. Episodes without progress still show the play badge.
- **The synopsis is expanded under every row** (grey, ~14 sp, line height 1.4), not hidden behind a
  tap. That is what makes the rows tall — worth copying, since our episode list has the same data.

### More Like This

A **vertical 3-column grid of 2:3 posters**, ~8–12 dp gaps, near-square corners, **no captions and no
badges at all** (no Top 10, no "New", no match %, no duration) — the artwork carries the title.
9 items visible; it scrolls as a grid, **not** a horizontal rail.

### Collection

Same skeleton, but the below-fold content becomes a **horizontal strip of 2:3 posters at ~110 dp
wide with no captions and no numbering**, in **chronological release order**. TMDB exposes this as
`belongs_to_collection` → `collection/{id}/parts`, so it is buildable, and it should be **hidden
entirely when the field is null** rather than showing an empty tab.

### Correction to §3.5 — title treatment

**These pages render the title as plain text, not logo art.** `Mr. & Mrs. Smith` and `Bones` are
bold white type at ~32 sp, left-aligned, sitting tight under the hero. No `<img>` logo anywhere on
either page.

So §3.5 needs a scope limit: **logo art belongs to billboard/poster-sized surfaces, not the title
page.** Use the TMDB logo where a wide-format brand mark genuinely helps (the home billboard, large
hero cards) and **plain text everywhere in the detail header** — that is what the reference actually
does, and it also sidesteps the 143×24-to-4256×525 aspect problem on a narrow screen.

### Feasibility

| Element | Ours |
|---|---|
| Skeleton 1–9 | **Yes** — all existing widgets/data; mostly restyle |
| `Resume` + progress block | **Yes** — `continue_watching` already has the numbers |
| Contextual `Download S…E…` label | **Label only** — we have no download feature; show it disabled or omit the row |
| `My List` / `Rate` / `Share` | **Yes** — local list exists; Rate is a local thumbs value; Share is a plain intent |
| Tabs + red rule | **Yes** — a 3 dp container, no package |
| Episodes tab with stills + per-row progress | **Yes** — TMDB `still_path`; progress from our DB |
| `More Like This` grid | **Yes** — TMDB `/recommendations`; render a `GridView`, not a rail |
| Collection strip | **Yes** — `belongs_to_collection`; hide the tab when null |
| Season pill + `i` | **Yes** — season picker already exists |
| Hero preview + mute | **No preview video** (`videos` are trailers we don't play inline); show the still, drop the mute button |

Implementation order that falls out of this: **the progress block and the contextual button label
are the highest-value changes** — they are cheap, they use data we already store, and they are what
makes the page read as "yours" rather than a catalog entry. Tabs and the poster grid are layout work
on existing queries.

### Implemented (§3.7 pass 1)

- **Tab strip** (`_TitleTabs`): `Episodes | More Like This` on a series, `Collection | More Like
  This` on a movie that has one; 1 px `#333` rule above, 3 dp `#E50914` segment sized to the label
  (`IntrinsicWidth` + `stretch` — inside a `Row` the width is otherwise unbounded and the layout
  asserts). When only one tab applies, the strip is skipped and the grid renders alone.
- **Cast and Created By moved above the strip.** They are metadata, not tab content; leaving them
  after the episodes sliver pushed the grid off-screen and made the strip render below the list.
- **More Like This is now a 3-column `GridView`** of 2:3 posters, 10 dp cross / 12 dp main spacing,
  4 dp radius, **no captions**, instead of a horizontal `MovieRow` rail.
- **Per-episode progress** on the currently-playing episode's still: 3 dp `#E50914` bar along the
  bottom edge, and the centred play badge is dropped for that row (the reference shows progress
  instead of a badge). Only the continuing episode can show a bar — we store one progress row per
  title, not per-episode history, so watched/unwatched marks on *other* episodes have no data.
- **Collection is a 3-column grid too** (user's call, deviating from the reference's horizontal
  strip): `GridView`, `shrinkWrap` + `NeverScrollableScrollPhysics`, 2:3 posters, 10/12 dp spacing,
  6 dp radius, red border + "Viewing" badge on the title you are on. Verified on *The Matrix*
  (4 parts, 3 across).

Verified on the emulator (`emulator-5554`, x64 debug build), because the phone auto-locked during
the run: strip renders with the red underline matching the label width, tapping *More Like This*
moves the underline and swaps in the 3-column grid, and the episode list sits directly under the
strip. 255/255 tests pass, analyzer clean (info only).

**Not yet verified visually:** the `Collection` tab on a movie that belongs to a franchise — the
gating code is identical, but the emulator run never reached such a title.

## 3.8 Continue Watching row (home) — and the tap inversion

Source: `docs/netflix-reference/continuewatching.png` (470×1024, ~1.305 px/dp → 360 dp viewport).
Geometry measured from the pixels, not estimated.

### Card geometry

| Part | px | dp |
|---|---|---|
| Card width | 133 | **~102** |
| Poster height | 186 | **~142** |
| Footer height | 68 | **~52** |
| Card total height | 254 | **~195** |
| Left gutter | 15 px | **~12** |
| Poster radius | — | ~4–6, top corners only |

Poster + footer read as **one card**: the poster supplies the rounded top corners, the footer supplies
the rounded bottom ones, same width, no seam or gap — not a floating button strip under a poster.

### Footer, top to bottom

1. **Progress bar at the very top of the footer**, ~4 px (~3 dp): light rail with a **short `#E50914`
   fill from the left** and a small knob at its end. Not at the poster's bottom edge — it sits in the
   footer, which is what visually welds the two halves together.
2. **Button row**, ~48 dp tall, two controls separated by a **hairline vertical divider** at the
   card's horizontal midpoint:
   - **left: circled `ⓘ`** (outline circle + serif i, transparent fill)
   - **right: the overflow control** — three vertical dots in Netflix.

### Heading

`Continue Watching for Jake` — bold white, 16 dp left margin, **profile name appended**. No trailing
control at all: no "See all", no chevron.

### Behaviour (as you specified)

| Tap | Result |
|---|---|
| **Poster / thumbnail** (or the centre play circle) | **Resume playback immediately** — straight into the player at the stored position |
| **`ⓘ`** | Opens the **movie/series information page** (our details screen) |
| **Right-hand button** | **`✕` — remove from Continue Watching.** Replaces Netflix's kebab |

The `✕` must be a real **`✕` glyph**, not the kebab with different behaviour — same slot, same weight,
hashing to `Icons.close`. Removing only deletes the row from the shelf (the progress row itself stays,
matching `continue_watching_rules.dart` semantics); no undo snackbar unless you ask for one.

### This inverts what we have today

Current `ContinueWatchingRow` in `lib/shared/widgets.dart` (~line 265) does the opposite of the
reference:

```dart
onTap: () => onItemClick(it.tmdbId, it.mediaType),   // poster -> DETAILS   (should be PLAY)
onPressed: () => onPlay(...)                          // centre icon -> PLAY (keep)
onTap: () => onRemove(it.tmdbId)                      // ✕ at top-right overlay
```

Gaps against the reference, all in that one widget:

1. **Poster tap must call `onPlay`, not `onItemClick`** — the single behavioural change you asked for.
2. **`onItemClick` moves to the `ⓘ` button** in the footer.
3. **`✕` moves from the top-right overlay into the footer's right slot**, replacing the kebab.
4. **Add the dark footer** (~52 dp, `#1a1a1a`-ish, same width as the poster, rounded bottom corners)
   with the progress bar at its top and the `ⓘ | ✕` row beneath.
5. **Drop the `S1 E2` text overlay and the title overlay** on the poster — the reference shows no text
   on the card at all. If you want the episode label, it belongs in the footer, not over the artwork.
6. Card grows from `width: 140` to **~102 dp wide / ~195 dp tall** in that row, `SizedBox(height: 210)`
   → **~205**.
7. Heading text `'▶️ Continue Watching'` → **`Continue Watching for <profile>`**, dropping the emoji.

Only `ContinueWatchingRow` changes; `home_screen.dart` already passes all three callbacks, so the
wiring is a rename of which control fires which — no new providers, no schema change. `onRemove`
already exists and deletes the Drift row.

### Verification

All three paths were exercised on the OnePlus (`3B15CQ0147B00000`), release build:

| Tap | Observed |
|---|---|
| **`ⓘ`** | Details route opened for *Die Hard* (hero, Resume, progress bar, cast). Player did not start. |
| **Poster** | `native player open: …master.m3u8 startAt=1800s` — resumed at exactly 30m 00s. Not the details page. |
| **`✕`** | Row deleted from Drift (`continue_watching` count 1 → 0) and the shelf disappeared on the next frame. |

Two things found during verification, both fixed:

- **The progress bar looked missing on a fresh row.** It was rendering correctly: *The Fifth Element*
  had `progress_ms=21747` of `duration_ms=7555505`, i.e. 0.3 %, so the red fill was sub-pixel. Not a
  bug — but worth knowing that a barely-started title reads as an empty track.
- **Pre-existing overflow in `MovieRow`** (not from this change): `width: height * 0.62` sized the
  poster from the full row height, ignoring the 6 dp gap and the two text lines beneath, so every
  card overflowed its `Column` by 22 dp (`BOTTOM OVERFLOWED BY 22 PIXEL` in debug builds). Changed to
  `width: (height - 40) / 1.5`, which reserves the text block and keeps the 2:3 poster.

### Resolving the resume prompt

`resumeBehavior` defaults to `Ask`, so tapping a card whose history exceeds 30 s opens the
"Resume playback?" dialog rather than seeking immediately — the poster tap is still one tap, but it
then needs a second confirmation. If "tap thumbnail → continue watching" should mean *no prompt*,
that is a **settings** change (`resume_behavior = Always`), not a change to this widget. Flagged
rather than assumed, since it alters behaviour for every play entry point.

## 4. Risks

- **Visual fidelity is your call, not mine.** I can read layout, colours and dimensions
  precisely, and I can look at screenshots, but "does this feel like Netflix" is a taste
  judgement. Plan for 1–2 review rounds per phase rather than one big reveal.
- **Rows are data-shaped.** Netflix rails are curated; TMDB gives us popularity/trending/
  genre lists. "Top 10" is a popularity proxy, not Netflix's real ranking — it should be
  labelled as such internally.
- **The redesign is broad.** Five screens plus a theme; phasing is what keeps it reviewable.
- **Existing behaviour must survive**: resume/progress, ad shield, source/server/subtitle
  switching, landscape+immersive player, profiles/sync. Every phase re-checks those.
- **The other session.** Someone else has been editing this tree. Before P1 I need to know
  whether that session is finished, or the redesign will collide with it.

---

## 5. Decisions I need before Phase R

1. **How faithful?** (a) visual language only — palette, type, spacing, card shapes, nav;
   or (b) full information architecture — billboard, typed rails, Top 10, landscape rows,
   episode cards. *(Recommended: b, phased.)*
2. **Bottom nav**: adopt Netflix's four tabs — Home / New & Hot / My Netflix / Search — or
   keep the current Home / Search / Watchlist and only restyle it? *(Recommended: keep our
   three, restyle — "New & Hot" needs data we don't have.)*
3. **Player overlay**: include it in this work, or leave the player untouched and do
   catalog screens only? *(Recommended: include the overlay in P5, accept that the embed's
   own controls can't be restyled.)*
4. **Reference first or capture-and-go?** Do you want to review `design-tokens.md` before I
   start P1, or should I capture the reference and continue straight into tokens+shell?
5. **Red**: keep `#E50914` (already ours) or sample Netflix's exact red from the captures and
   match it?
