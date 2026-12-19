#!/usr/bin/env bash
# P1 evidence, part 3: the things parts 1–2 could not finish.
#  * Discover paging AFTER the prefetch-trigger fix (the part-1 run showed page 2
#    was never fetched: 8 flings, still page 1).
#  * TV episodes / cast and the movie collection row screenshots.
set -u
cd "$(dirname "$0")/.."
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots

fail() { echo "!! $*" >&2; exit 1; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$1" 2>&1 | head -4 | tr '\n' ' ' | cut -c1-200; }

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
  echo "     OCR: $(ocr "docs/shots/$1.png")"
}

scroll() { # scroll <count> <from_y> <to_y>
  for _ in $(seq 1 "$1"); do
    require_device
    "$ADB" shell input swipe 270 "$2" 270 "$3" 200 >/dev/null 2>&1
    sleep 3
  done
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

# ── 1. Discover paging with the fixed prefetch trigger ──────────────────────
run_route p1-discover /discover 20 \
  --dart-define=START_ROUTE=/discover \
  --dart-define=DISCOVER_TYPE=tv --dart-define=DISCOVER_SORT=popularity.desc \
  --dart-define=DISCOVER_GENRE=10759
shoot p1-discover-genre
echo "  --- scrolling to the bottom (paging trigger) ---"
scroll 6 900 300
sleep 6
echo "  --- discover page log ---"
"$ADB" logcat -d | grep -E '\[TMovies\] discover page' | sed 's/.*\[TMovies\] //'
shoot p1-discover-paged

# ── 2. TV details: episodes, then cast/created-by ───────────────────────────
run_route p1-details-tv /details/1399/tv 22 --dart-define=START_ROUTE=/details/1399/tv
shoot p1-details-tv
scroll 3 900 400
shoot p1-details-tv-episodes
scroll 4 900 400
shoot p1-details-tv-cast

# ── 3. Movie details: collection + more like this ───────────────────────────
run_route p1-details-movie /details/155/movie 22 --dart-define=START_ROUTE=/details/155/movie
scroll 4 900 400
shoot p1-details-movie-collection
scroll 3 900 400
shoot p1-details-movie-more

echo "=== done ==="
ls -l docs/shots/p1-*.png
