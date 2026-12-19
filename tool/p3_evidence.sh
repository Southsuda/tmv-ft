#!/usr/bin/env bash
# P3 evidence: screenshots of the new screens (settings / profiles / sign-in).
# Each screenshot is OCR-checked, and the app's own `start route:` log line is
# asserted so a stale APK cannot masquerade as the right screen.
set -u
cd "$(dirname "$0")/.."
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots/p3

fail() { echo "!! $*" >&2; exit 1; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$1" 2>&1 | head -5 | tr '\n' ' ' | cut -c1-260; }

require_device() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    "$ADB" get-state 2>/dev/null | grep -q device && return 0
    sleep 6
  done
  fail "emulator is not online"
}

shoot() {
  require_device
  "$ADB" shell screencap -p /sdcard/p3.png >/dev/null 2>&1
  "$ADB" pull /sdcard/p3.png "docs/shots/p3/$1.png" >/dev/null 2>&1
  local size; size=$(stat -c%s "docs/shots/p3/$1.png" 2>/dev/null || echo 0)
  [ "$size" -gt 5000 ] || fail "docs/shots/p3/$1.png is $size bytes"
  echo "  -> docs/shots/p3/$1.png ($size bytes)"
  echo "     OCR: $(ocr "docs/shots/p3/$1.png")"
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
  # Poll for the app's own route line: with Firebase initialising at launch a
  # fixed sleep is either wasteful or too short on a cold emulator.
  local started=""
  for _ in $(seq 1 30); do
    sleep "$settle"
    started=$("$ADB" logcat -d | grep "start route" | tail -1 | sed 's/.*\[TMovies\] //')
    [ -n "$started" ] && break
  done
  echo "  app says: $started"
  echo "$started" | grep -q "$route" || fail "running app is not on $route (got '$started')"
}

run_route p3-settings /settings 6 --dart-define=START_ROUTE=/settings
shoot p3-settings-top
"$ADB" shell input swipe 270 900 270 300 200 >/dev/null 2>&1; sleep 3
shoot p3-settings-playback
"$ADB" shell input swipe 270 900 270 300 200 >/dev/null 2>&1; sleep 3
shoot p3-settings-sources

run_route p3-profiles /profiles 6 --dart-define=START_ROUTE=/profiles
shoot p3-profiles

run_route p3-auth /auth 6 --dart-define=START_ROUTE=/auth
shoot p3-auth

echo "=== done ==="
ls -l docs/shots/p3/
