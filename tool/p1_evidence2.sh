#!/usr/bin/env bash
# P1 evidence, part 2: search typing + details screens. Screenshots are verified
# with tool/ocr.ps1 (Windows OCR) rather than trusted by filename — the first run
# produced a screenshot of an ANR dialog that looked fine by size alone.
set -u
cd "$(dirname "$0")/.."
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots
W=540; H=1200; NAV_Y=$((H - 60))

fail() { echo "!! $*" >&2; exit 1; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$1" 2>&1 | head -6; }

require_device() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    "$ADB" get-state 2>/dev/null | grep -q device && return 0
    sleep 6
  done
  fail "emulator is not online"
}

shoot() {
  require_device
  "$ADB" shell screencap -p /sdcard/p1.png >/dev/null 2>&1
  "$ADB" pull /sdcard/p1.png "docs/shots/$1.png" >/dev/null 2>&1
  local size; size=$(stat -c%s "docs/shots/$1.png" 2>/dev/null || echo 0)
  [ "$size" -gt 10000 ] || fail "docs/shots/$1.png is $size bytes — screencap failed"
  echo "  -> docs/shots/$1.png ($size bytes)"
  echo "     OCR: $(ocr "docs/shots/$1.png" | tr '\n' ' ' | cut -c1-220)"
}

run_route() {
  local name="$1" route="$2" settle="$3"; shift 3
  echo "=== $name   route=$route"
  require_device
  local build; build=$("$FLUTTER" build apk --debug "$@" 2>&1 | tail -3)
  echo "$build" | grep -q "Built build" || fail "build failed: $build"
  require_device
  local inst; inst=$("$ADB" install -r build/app/outputs/flutter-apk/app-debug.apk 2>&1 | tail -2)
  echo "$inst" | grep -q "Success" || fail "install failed: $inst"
  "$ADB" logcat -c >/dev/null 2>&1
  "$ADB" shell am force-stop $PKG
  "$ADB" shell am start -n $ACT >/dev/null
  sleep "$settle"
  local started; started=$("$ADB" logcat -d | grep "start route" | tail -1 | sed 's/.*\[TMovies\] //')
  echo "  app says: $started"
  echo "$started" | grep -q "$route" || fail "running app is not on $route (got '$started')"
}

# ── 1. Search: seeded results, then REAL typed input replacing the query ─────
run_route p1-search /search 25 \
  --dart-define=START_ROUTE=/search --dart-define=SEARCH_QUERY=batman
shoot p1-search-results
echo "  --- clearing the field and typing 'the dark knight' ---"
"$ADB" shell input keyevent 123 >/dev/null 2>&1          # MOVE_END
for _ in 1 2 3 4 5 6; do "$ADB" shell input keyevent 67 >/dev/null 2>&1; done  # DEL x6
sleep 1
"$ADB" shell input text "the%sdark%sknight"
sleep 8
echo "  --- search log after host typing ---"
"$ADB" logcat -d | grep -E '\[TMovies\] search' | sed 's/.*\[TMovies\] //' | tail -4
"$ADB" shell input keyevent 4 >/dev/null 2>&1            # dismiss keyboard
sleep 2
shoot p1-search-typed
echo "  --- anr check (should print nothing) ---"
"$ADB" logcat -d | grep -iE "ANR in com.tmovies|not responding" | tail -3

echo "  --- tap Home tab, then Watchlist tab ---"
"$ADB" shell input tap 90 $NAV_Y; sleep 8; shoot p1-home
"$ADB" shell input tap 450 $NAV_Y; sleep 8; shoot p1-watchlist

# ── 2. TV details: seasons/episodes/cast/created-by ─────────────────────────
run_route p1-details-tv /details/1399/tv 22 --dart-define=START_ROUTE=/details/1399/tv
shoot p1-details-tv
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2; shoot p1-details-tv-episodes
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2; shoot p1-details-tv-cast
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2; shoot p1-details-tv-more

# ── 3. Movie details: director + collection + more like this ────────────────
run_route p1-details-movie /details/155/movie 22 --dart-define=START_ROUTE=/details/155/movie
for _ in 1 2 3 4; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2; shoot p1-details-movie-collection
for _ in 1 2 3; do "$ADB" shell input swipe 270 900 270 250 150 >/dev/null 2>&1; sleep 2; done
sleep 2; shoot p1-details-movie-more

echo "=== done ==="
ls -l docs/shots/p1-*.png
