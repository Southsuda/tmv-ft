#!/usr/bin/env bash
# P1 evidence run: build per deep-linked route, drive the real app over adb, and
# screenshot the screens into docs/shots/.
#
# Two traps this script guards against (both cost a wasted run before):
#  1. `flutter.bat` on Windows goes through cmd.exe, which treats `&` as a command
#     separator — so route args are separate --dart-define flags, never a
#     `?a=b&c=d` query inside START_ROUTE.
#  2. A failed build/install silently leaves the PREVIOUS apk installed, and the
#     screenshots then show the wrong screen. Every step is therefore checked:
#     the build must print "√ Built", the install "Success", and the app's own
#     `start route:` log line must match what we asked for.
set -u
cd "$(dirname "$0")/.."   # repo root — relative paths below are project-relative
echo "cwd: $(pwd)"
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots

# 540x1200 framebuffer keeps the swiftshader emulator stable under screencap.
W=540; H=1200
NAV_Y=$((H - 60))
fail() { echo "!! $*" >&2; exit 1; }

require_device() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    "$ADB" get-state 2>/dev/null | grep -q device && return 0
    sleep 6
  done
  fail "emulator is not online"
}

shoot() { # shoot <name>
  require_device
  "$ADB" shell screencap -p /sdcard/p1.png >/dev/null 2>&1
  "$ADB" pull /sdcard/p1.png "docs/shots/$1.png" >/dev/null 2>&1
  local size; size=$(stat -c%s "docs/shots/$1.png" 2>/dev/null || echo 0)
  [ "$size" -gt 10000 ] || fail "docs/shots/$1.png is $size bytes — screencap failed"
  echo "  -> docs/shots/$1.png ($size bytes)"
}

run_route() { # run_route <name> <expected-route> <settle> [defines…]
  local name="$1" route="$2" settle="$3"; shift 3
  echo "=== $name   route=$route"
  require_device
  local build; build=$("$FLUTTER" build apk --debug "$@" 2>&1 | tail -3)
  echo "$build" | grep -q "Built build" || fail "build failed:\n$build"
  require_device
  local inst; inst=$("$ADB" install -r build/app/outputs/flutter-apk/app-debug.apk 2>&1 | tail -2)
  echo "$inst" | grep -q "Success" || fail "install failed: $inst"
  "$ADB" logcat -c >/dev/null 2>&1
  "$ADB" shell am force-stop $PKG
  "$ADB" shell am start -n $ACT >/dev/null
  sleep "$settle"
  local started
  started=$("$ADB" logcat -d | grep "start route" | tail -1 | sed 's/.*\[TMovies\] //')
  echo "  app says: $started"
  echo "$started" | grep -q "$route" || fail "running app is not on $route (got '$started') — stale apk?"
}

# ── 1. Search: seeded query, real host typing, then the nav tabs ─────────────
run_route p1-search /search 22 \
  --dart-define=START_ROUTE=/search --dart-define=SEARCH_QUERY=batman
shoot p1-search-results
"$ADB" shell input text "the%sdark%sknight"
sleep 5
echo "  --- search log after host typing ---"
"$ADB" logcat -d | grep -E '\[TMovies\] search' | sed 's/.*\[TMovies\] //' | tail -3
shoot p1-search-typed
"$ADB" shell input keyevent 4   # dismiss the keyboard
sleep 1
echo "  --- tap Home tab (1st of 3) ---"
"$ADB" shell input tap 90 $NAV_Y; sleep 6
shoot p1-home
echo "  --- tap Watchlist tab (3rd of 3) ---"
"$ADB" shell input tap 450 $NAV_Y; sleep 6
shoot p1-watchlist

# ── 2. Discover: genre filter (what Home's "View All" passes), then page 2 ──
run_route p1-discover /discover 18 \
  --dart-define=START_ROUTE=/discover \
  --dart-define=DISCOVER_TYPE=tv --dart-define=DISCOVER_SORT=popularity.desc \
  --dart-define=DISCOVER_GENRE=10759
"$ADB" logcat -d | grep -E '\[TMovies\] discover' | sed 's/.*\[TMovies\] //'
shoot p1-discover-genre
for _ in 1 2 3 4 5 6 7 8; do
  "$ADB" shell input swipe 270 900 270 250 120 >/dev/null 2>&1
  sleep 1
done
sleep 5
echo "  --- after 8 flings (paging trigger) ---"
"$ADB" logcat -d | grep -E '\[TMovies\] discover page' | sed 's/.*\[TMovies\] //'
shoot p1-discover-paged

# ── 3. TV details: seasons/episodes/cast/created-by ─────────────────────────
run_route p1-details-tv /details/1399/tv 20 --dart-define=START_ROUTE=/details/1399/tv
shoot p1-details-tv
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2
shoot p1-details-tv-episodes
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2
shoot p1-details-tv-cast

# ── 4. Movie details: director + collection + more like this ────────────────
run_route p1-details-movie /details/155/movie 20 --dart-define=START_ROUTE=/details/155/movie
for _ in 1 2 3 4; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2
shoot p1-details-movie-collection

echo "=== done ==="
ls -l docs/shots/p1-*.png
