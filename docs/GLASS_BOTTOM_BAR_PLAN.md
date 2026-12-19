# Glass bottom bar: collapse-on-scroll plan

Sources compared:

- `Downloads/bottom_bar_behavior_specification.md` (target behaviour)
- `VID_20261022_155353.mp4` — 480×1046, 7.94 s, 30 fps; dark capture, visible band rows 454–591
  (two floating frosted circles: left home, right search, over full-bleed content)
- HushGram `GlassTabBar.java` (2,533 lines), `GlassScrollHide.java` (647), `GlassTabSlide.java` (297),
  `GlassTabBarPatch.kt` (41) — GPL-3.0

## 1. What the spec asks for

Two containers, both 56–60 dp tall, fully rounded, glass:

| | Expanded | Collapsed (scrolled down) |
|---|---|---|
| Left pill | 4 icons, ~75–80 % of bar row, left anchored 16 dp | 1:1 circle (56×56) on the active icon, same left anchor |
| Inactive icons | opacity 1 | opacity 0, ~12 dp left drift, not hittable |
| Right search circle | 56×56, right anchored 16 dp | **unchanged** |

Fill `rgba(40,40,45,0.55)`, blur `20 px` + `saturate(180 %)`, 1 px inner border `rgba(255,255,255,0.25)`,
radius 9999. Collapse ≈ 0.30 s on a damped spring (`stiffness 350, damping 30`); expand the same.
Collapse fires on scroll down, expand on scroll up. Only the two containers take touches — the middle
gap stays click-through.

## 2. How HushGram does it (the mechanism worth copying)

**Structure.** The patch changes no bytecode: it finds Instagram's own views by resource name
(`tab_bar`, `tab_bar_shadow`, `layout_container_main`), keeps their children and listeners, and installs
a `Drawable` background that paints the pill. Everything else is translation/alpha on the existing tabs.

**Blur without a screenshot.** On Android 12+, the views under the bar are recorded into a `RenderNode`
at 1/4 scale, clipped to a rounded `Outline`, and given
`RenderEffect.createChainEffect(saturation 1.5 ColorMatrix, blur 18 dp, CLAMP)`. It is re-recorded at
most every 33 ms, skipped when the frame is already late (>5 ms), with a 150 ms catch-up. `SurfaceView`
video is excluded (it would show a stale frame); `TextureView` comes through. Below API 31 the same tint
is drawn more opaque — no blur, no crash.

**Collapsed state.** `GlassScrollHide` only ever *translates* the bar. The shrink-to-circle is the
"liquid" look's compact row: `compact` animates 0→1 over **260 ms, `DecelerateInterpolator`**; the
selected tab slides toward the pill's leading edge (`wanted += (start - wanted) * compact`), the others
get `alpha = 1 - compact` and are tucked (non-touchable) at 1. Search is already split into its own
circle (`SEARCH_GAP_DP = 8`) and does not move.

**Scroll trigger.** Direction comes from the finger, wrapped at the window callback — not from a list
listener. A drag must be mostly vertical and travel **24 dp** (`SLOP_DP`) before it counts, and must turn
back 24 dp to flip, so jitter can't flicker the bar. The list is whatever is under the finger
(`canScrollVertically`), and the bar only hides when that list is already away from its top. While
hidden, a 120 ms timer watches that list and restores the bar when it reaches the top, leaves the screen,
or the app pauses. Tab change and Back restore immediately.

**Geometry numbers.** Pill = 90 % of screen width (5 % clear each side), capped at 420 dp; tabs inset
7 dp; pill `FIT_GAP_DP = 1` top/bottom inside the bar's height; highlight capsule inset 4 dp and grown
4 dp; highlight `0x40FFFFFF`, edge `0x33FFFFFF`; corner radius clamped to half the height.

## 3. Gap against what we already ship

`lib/app/widgets/glass_bottom_bar.dart` (281 lines) already has the hard part:

- floating pill + separate search circle, 10 dp gap
- `BackdropFilter(blur(18))`, tint `0x80141416`, hairline `white@14 %`, soft shadow
- 58 dp height, 94 % width clamped 280–480, highlight capsule `AnimatedPositioned` 280 ms `easeOutCubic`

Missing versus the spec and the patch:

1. **No collapse.** The pill is a fixed-width `Expanded`; nothing listens to scroll.
2. **No scroll source.** The shell (`_BottomNavScaffold`) is stateless and passes no notifications down.
3. **Blur is 18, no saturation pass**, border 14 % vs the spec's 25 %.
4. **Timing** 280 ms `easeOutCubic` vs the patch's 260 ms decelerate (both are fine; pick one).
5. **No hysteresis**, so a naive listener would flicker on small reversals.

## 4. Plan

**P1 — collapse controller.**
`lib/app/widgets/bar_collapse.dart`: a `ChangeNotifier`/`ValueNotifier<double>` holding `0..1`,
an `AnimationController(260 ms, Curves.easeOutCubic)`, and `nudge(dy)` implementing the patch's
hysteresis: accumulate vertical drag; cross ±24 dp → target 0 or 1; ignore horizontal-dominant drags.
Force-expand API for tab change, route push, `extentBefore == 0`, and any tap on the bar.

**P2 — wire the scroll source.**
`_BottomNavScaffold` becomes a `ConsumerStatefulWidget`, wraps `child` in
`NotificationListener<ScrollNotification>` and feeds only `depth == 0` notifications from vertical
scrollables. Horizontal rails (the home rows) must not collapse the bar. Guard: only collapse while
`metrics.extentBefore > 0`.

**P3 — animate the pill.**
Replace the `Expanded` pill with `AnimatedBuilder` + `SizedBox(width: lerp(pillWidth, 56, t))` anchored
left; the search circle keeps its fixed 56 size and the 10 dp gap. The selected tab's slot collapses to
the circle centre; the other three get `Opacity(1 - t)` + `Transform.translate(dx: -12 * t)` and
`IgnorePointer(ignoring: t > 0.5)`. Keep the highlight capsule inside the shrinking pill so it reads as
the circle's glow at t = 1.

**P4 — glass polish.**
Bump `sigma` 18 → 20 and compose a saturation pass:
`ImageFilter.compose(outer: ColorFilter.matrix(saturate 1.8), inner: ImageFilter.blur(20))`.
Raise the rim to `white@25 %`. Optionally a 1 dp top sheen gradient (the patch's `keepSheen`).

**P5 — performance.**
`BackdropFilter` re-rasterises the layer beneath on every width change, so the collapse itself is the
expensive moment. Wrap the bar in a `RepaintBoundary`, keep the blur clipped to the animated width (not
the full row), and measure with `flutter run --profile` + DevTools timeline on the phone. If a frame
budget is missed, drop sigma during the animation and restore it when settled — the same trick the patch
uses (record at 1/4 scale, at most every 33 ms).

## 5. Verification

1. `adb shell screenrecord --time-limit 12 /sdcard/bar.mp4`, scroll down then up, pull the file,
   `ffmpeg -vf fps=30` and measure the pill's width per frame: 56 px at rest collapsed, back to full
   after scroll up, search circle width constant.
2. Contact sheet of the transition to confirm the inactive icons fade and drift rather than pop.
3. Tap the empty middle while collapsed and confirm the content underneath receives the tap.
4. Collapse, switch tabs from the User/Home tab bar, confirm the bar expands.
5. `flutter test` for the controller (hysteresis, 24 dp threshold, force-expand) — pure Dart, no widgets.

## 6. Decisions taken

- **Timing**: 300 ms spring — `SpringDescription(mass: 1, stiffness: 350, damping: 30)`, as the spec asked.
- **Scope**: every tab. The bar collapses wherever a first-level vertical scroller reports movement, so a
  short screen that doesn't scroll (the User tab, for instance) simply never collapses.
- **Avatar**: the User tab renders the active profile's colour + initial at 24 dp with a hairline ring,
  instead of the person glyph, in both the expanded pill and the collapsed circle.
- Blur stays at 20 dp; the saturation pass is not applied yet (one extra filter per frame).
- **Icon-only, 46 dp tall.** The labels were cut and the bar slimmed from 58 dp; each item keeps its
  name as a `Semantics` label so screen readers and `uiautomator` still resolve "Home", "User", etc.

## 7. Still open

- Perf measurement of the width animation with `BackdropFilter` on the phone (P5) — not yet profiled.
- Haptics on collapse/expand: currently only on tab taps, as before.

