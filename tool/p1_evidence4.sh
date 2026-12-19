#!/usr/bin/env bash
# P1 evidence, part 4: the two details sections the emulator kept dying before
# reaching (it crashes in gfxstream on screens that hold large backdrop images).
# Runs at 360x800 to shrink the framebuffer the GL translator has to push.
set -u
cd "$(dirname "$0")/.."
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots

fail() { echo "!! $*" >&2; exit 1; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$1" 2>&1 | head -4 | tr '\n' ' ' | cut -c1-220; }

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
  [ "$size" -gt 5000 ] || fail "docs/shots/$1.png is $size bytes"
  echo "  -> docs/shots/$1.png ($size bytes)"
  echo "     OCR: $(ocr "docs/shots/$1.png")"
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

# ── Movie: scroll past cast to director + collection + more like this ────────
run_route p1-details-movie /details/155/movie 25 --dart-define=START_ROUTE=/details/155/movie
for n in 1 2 3 4; do
  require_device
  "$ADB" shell input swipe 180 600 180 200 200 >/dev/null 2>&1
  sleep 4
done
sleep 2; shoot p1-details-movie-collection
"$ADB" shell input swipe 180 600 180 250 200 >/dev/null 2>&1; sleep 4
shoot p1-details-movie-more

# ── TV: episodes list ───────────────────────────────────────────────────────
run_route p1-details-tv /details/1399/tv 25 --dart-define=START_ROUTE=/details/1399/tv
for n in 1 2 3; do
  require_device
  "$ADB" shell input swipe 180 600 180 200 200 >/dev/null 2>&1
  sleep 4
done
sleep 2; shoot p1-details-tv-episodes
for n in 1 2 3 4; do
  require_device
  "$ADB" shell input swipe 180 600 180 200 200 >/dev/null 2>&1
  sleep 4
done
sleep 2; shoot p1-details-tv-cast

echo "=== done ==="
