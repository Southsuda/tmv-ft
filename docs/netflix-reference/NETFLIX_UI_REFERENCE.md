# Netflix UI reference — measured from the app

Captured from the real Netflix Android app on the user's phone, not from memory or marketing shots.
This is the spec to build TMovies against.

**Provenance**
- Device: OnePlus `CPH2747`, Android 16, screen **1272 × 2772 px @ 560 dpi** → **363 × 792 dp**, density ×3.5
- Netflix: `com.netflix.mediaclient` **9.87.1 build 9 74620**, region ID
- Method: `adb exec-out screencap` (native res) + `uiautomator dump` next to every shot, so every number
  below is a **measured bound ÷ 3.5**, not an estimate. Colours are 12×12 px averaged patches
  (`Pillow`, sampled off text glyphs). Screenshots are read with vision for composition.
- Raw evidence in this folder: `nf-01.png` (profile picker), `nf-02-home.png`, `nf-03-rows.png`,
  `nf-04-rows2.png`, `nf-05-details.png`, `nf-06-episodes.png`, `nf-07-search.png` + matching `.xml`.
- Browsed read-only: no titles added to My List, nothing downloaded, no profile/settings changed.

---

## 1. Colour tokens

| Token | Value (measured / derived) | Where |
|---|---|---|
| `bg.base` | **#000000** | rails area, details page, episodes page |
| `bg.ambient` | **#060301 – #080502** | feed above the rails — the hero artwork tints the background; it is *not* a flat black there |
| `accent.red` | **#E50914** | badges (`#E12014` measured on a circular badge), brand mark |
| `text.primary` | **#FFFFFF** | titles, row headers, button labels on dark |
| `text.secondary` | ~**#B3B3B3** (Netflix's standard grey; captures read warmer because of the ambient tint) | metadata, synopsis, credits |
| `surface.dock` | **#383838** | floating bottom dock |
| `surface.chip` | **#26201D** measured over artwork → token is a dark neutral (~#242424) at high alpha | category pills |
| `surface.selectedTab` | **#2D2D2D** | selected tab pill on details, circular action buttons |
| `btn.primary` | **#FFFFFF** fill, **#000000** label/icon | Play buttons |
| `btn.secondary` | **#3A3836** (home) / **#262626** (details Download) | My List / Download |
| `divider` | none — separation is pure spacing on black | everywhere |

## 2. Type scale (from node heights ÷ 3.5)

| Role | Node height | Size |
|---|---|---|
| Row header ("International TV Shows") | 27 dp | **20 sp, semibold** |
| Details title ("Doctor X: Mafia in White") | 44 dp | **26 sp, bold**, centered |
| Details rank line ("#1 in TV Shows Today") | 31 dp | 16 sp, semibold |
| Tab labels (Episodes / Collection / …) | 27 dp | 15–16 sp, semibold |
| Button labels (Play / Download / My List) | 24 dp | 15–16 sp, medium |
| Synopsis | 69 dp over 3–4 lines | 14 sp / 20 dp line height |
| Episode title ("1. Episode 1") | 18 dp | 14 sp, medium |
| Episode duration ("1h 6m") | 17 dp | 12 sp, secondary |
| Metadata line (2026 · 18+ · Limited Series) | 17 dp | 12–13 sp |
| Starring / Creators | 15 dp | 13 sp, secondary |
| Bottom-nav labels | 12 dp box | 9–10 sp |
| Category pill labels | — | 13–14 sp, medium |

## 3. Home

```
status bar            0 – 44 dp      system
top bar              44 – 88 dp      logo + "Home" left, download + bell right
category pills       100 – 148 dp    Shows | Movies | Games | Halloween (scrolls)
billboard card       164 – 647 dp    323 × 483 dp, 20 dp side margins
meta line            ~501 dp         Show · Scandalous · Romantic · Soap Opera
buttons              ~537 / ~586 dp   Play (white)  /  My List (dark)
first rail header    ~666 dp
rail cards           ~699 dp         starts immediately under the header
floating dock        728 – 776 dp    310 × 48 dp, 27 dp side margins, 16 dp from bottom
```

**Top bar** — 44 dp tall, transparent over the ambient background. Red `N` mark at the left edge,
"Home" as a white bold label beside it. Right side: download icon and bell, each a 44 dp tap target,
each carrying a **red circular count badge** (badge ~19 dp, white 10 sp numeral) top-right.

**Category pills** — horizontally scrolling row, 48 dp tall, fully rounded (radius 24 dp), dark
translucent fill, 13–14 sp white label, **16 dp left inset, 6 dp gap** between pills. They filter the
feed by content type (Shows / Movies / Games / seasonal). No visible selected state in the capture —
selection is content-driven, so don't over-style an "active" pill.

**Billboard** — a *card*, not a full-bleed hero: **323 × 483 dp** (2:3), 20 dp side margins,
**radius ~12 dp**, thin light border. The artwork carries the title treatment (Netflix gets per-title
logo art; we won't). Over the lower third: a **transparent → near-black vertical gradient** so the
type reads. Contents, bottom-anchored:
- title (artwork), then a centered metadata line `Show · Scandalous · Romantic · Soap Opera` at 13 sp
- **Play Show** — white fill, black label, full width minus 16 dp inset, **48 dp tall, radius 4 dp**
- **My List** — dark translucent fill (`#3A3836`), white label + `+` icon, same size, 8 dp below

**Rails** — header 20 sp semibold with **5 dp** gap to the cards, 16 dp left inset.
Cards are **portrait 2:3**: **102 × 153 dp**, **6 dp** gap between cards, **radius ~4 dp**, clipped at
the right edge to signal horizontal scrolling. **Row pitch 190 dp** (header + cards + whitespace), no
dividers. Card titles live inside the artwork; there is no separate label under the card.

**Top 10 rail** — same 2:3 cards, but each card is preceded by an **oversized rank numeral**: digits
are white with **transparent fill and a white outline**, roughly the height of the poster, sitting
left of and slightly overlapping the card's left edge. Header reads
"Top 10 TV Shows in Indonesia Today".

**Floating dock** — 310 × 48 dp, **radius 24 dp** (pill), `#383838`, 27 dp side margins, 16 dp above
the bottom edge. Four items, evenly spaced: **Home, Clips, Search, My Netflix**; 9–10 sp labels under
thin outlined icons; the active item has a **soft translucent oval** behind its icon; the last tab is
the **profile avatar** (colourful rounded square), not a line icon.

## 4. Title page (details)

```
back button          44 dp tall, top-left, 56 × 44 dp
preview video        92 – 297 dp      full-width 16:9 (363 × 204 dp) + 72 dp circular mute at bottom-right
title                centered, 26 sp bold, ~18 dp below the preview
meta line            12–13 sp:  2026  ·  18+  ·  Limited Series   (+ SDH icon)
rank line            "#1 in TV Shows Today"  16 sp, with a small red block
Play                 431 – 479 dp   343 × 48 dp, #FFFFFF fill, black label, radius 4 dp
Download             487 – 535 dp   343 × 48 dp, #262626 fill, white label
synopsis             14 sp, ~3–4 lines
Starring: …          13 sp secondary, tappable ("… more")
Creators: …          13 sp secondary
action row           4 items, each ~74 × 74 dp: Set Reminders / My List / Rate / Share —
                     circular dark (#2D2D2D) icon buttons with 12 sp labels beneath
sticky tab row       48 dp tall, pinned: Episodes | Collection | Trailers & More | More Like This
                     selected tab gets a #2D2D2D pill; tab labels 15–16 sp
```

Notes: the preview is a muted autoplaying trailer with a mute toggle — TMovies has no trailer source,
so this slot becomes the **backdrop image** at the same 16:9 geometry. `Download` has no TMovies
equivalent; the natural substitution is **My List** (or omit and keep one action row).

## 5. Episodes (inside the title page)

```
season row           ~31 dp: "Limited Series" + maturity info + "Download All" (right)
episode card         171 dp tall still, full width (16:9-ish), radius 0
  overlay            "1. Episode 1" 14 sp at bottom-left of the still, duration 12 sp under it
  download button    ~60 × 80 dp, overlaid right
  synopsis           below the still, 13–14 sp secondary, 2–3 lines
episode pitch        192 dp
```

The tab row is **sticky** while the title page scrolls under it.

## 6. Search

```
search field         36 dp tall (251 dp wide): back arrow | "Search shows, movies, games…" | mic
section header       "Recommended TV Shows & Movies", 20 sp semibold, 27 dp node
result row           ~76 dp pitch: poster thumb at left, title 15–16 sp, circular play button 32 dp right
```

Search is **list-first** with a thumbs-and-play layout, not a grid, and the idle state is a
recommendation list rather than "Top Searches" tiles.

## 7. Profile picker

"Choose Your Profile" heading (~20 sp), then a **3-column grid of profile cards**: ~100 dp wide,
names 16 sp beneath, 12 dp gaps, plus an **Edit** tile. Our `ProfilesScreen` currently uses coloured
circles; Netflix's is a bordered avatar card with the name under it.

---

## 8. What transfers to TMovies, and what can't

| Netflix thing | Verdict for TMovies |
|---|---|
| True-black base + ambient tint from the hero art | **Do it.** Tint can be derived from the backdrop's dominant colour (we already receive `backdrop_path`). |
| Floating pill dock, 4 tabs | **Do it**, but keep our tabs (Home / Search / Watchlist) unless we add a data source for "Clips"/"New & Hot". The active-oval treatment and 48 dp/24 dp geometry transfer directly. |
| Category pills | **Do it** — map to our existing TMDB genre/type filters (Movies / TV / Genres). |
| Billboard card with Play + My List | **Do it.** Title becomes text (no logo art); metadata from TMDB; same 323×483 card, gradient, buttons. |
| 2:3 rail cards, 102×153 dp, 6 dp gap, 190 dp pitch | **Do it** — our `MovieCard` is already 2:3; resize to these exact values. |
| Top 10 with outlined numerals | **Do it**, ranked from TMDB popularity. Label it internally as a proxy — Netflix's ranking isn't available. |
| Details: 16:9 top area, centered title, meta, rank, stacked Play/Download, synopsis, credits, action row, sticky tabs | **Do it.** Replace our backdrop+chips+list layout. Download → My List. |
| Large episode cards with still, number, duration, synopsis | **Do it** — replaces our `ListTile` rows. |
| Search list with circular play buttons | **Do it** — replaces our row list; keeps our existing debounce logic. |
| Red circular count badges, "New Episode"/"Recently Added"/"TOP 10" on cards | **Can't** — those are baked into Netflix's artwork or come from its catalogue. `TOP 10` badges we can render ourselves; per-card "New Episode" flags need TMDB data we don't fetch. |
| Per-title logo artwork | **Can** — my first pass was wrong. TMDB's `/{movie\|tv}/{id}/images` returns 10–17 logos per title (mostly transparent PNG, a few SVG), and the app we benchmarked against gets them from Cinemeta/MetaHub instead. See §3.5 of `NETFLIX_UI_PLAN.md` for the sourcing rule, fallback chain and layout. |
| Preview trailer + mute button | **Can't** — no trailer source wired in; use the backdrop. |
| Download / Clips / Games | **Out of scope** — no equivalents. |

## 9. Motion (observed behaviour, not measured)

- Rails scroll horizontally with momentum; the page scrolls vertically with no dividers.
- The title page's tab row pins on scroll; content swaps under it.
- Buttons and cards dim/scale slightly on press; there is no ripple/halo like Material.
- Page transitions are a plain slide/fade — no shared-element hero.

## 10. Player overlay

Captured separately from the twelve supplied player and title-page screenshots. The player is
specified in **§3.6 of `NETFLIX_UI_PLAN.md`** and title pages / tabs / episode lists in **§3.7** —
those sections are the authority for those surfaces, including which controls our WebView overlay
can actually drive through the injected `<video>` bridge.

Remaining gaps in this reference:

- **"New & Hot" and "My Netflix" tabs not captured** — Home, title page, episodes, search and the
  profile picker cover every pattern our screens need.
- Sample size: one profile, one region, one device. Netflix varies rows by account and region; the
  *layout system* above is stable, the row names are not.
