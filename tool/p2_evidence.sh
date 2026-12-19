#!/usr/bin/env bash
# P2 evidence: the player-hardening paths, driven through their real code with
# --dart-define hooks (the same idea as RESUME_OVERRIDE) so logcat shows each
# acceptance criterion without pixel-tapping popup menus.
#
#  acceptance 1: "switching source mid-playback recovers"
#      -> PLAYER_SWITCH_DEMO  (rebuilds the URL on the other source mid-playback)
#  acceptance 2: "an episode ending advances to the next with the correct URL"
#      -> PLAYER_AUTONEXT_DEMO (reports S1E1 as finished -> S1E2 URL)
#  plus: server override in the URL, failure fallback Vidfast -> Vidcore,
#        the 3 s UI hide timer firing, and the episode-title cache.
set -u
cd "$(dirname "$0")/.."
ADB="$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe"
FLUTTER=/c/src/flutter/bin/flutter
PKG=com.tmovies.flutter
ACT=$PKG/com.tmovies.tmovies_flutter.MainActivity
mkdir -p docs/shots/p2

fail() { echo "!! $*" >&2; exit 1; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$1" 2>&1 | head -3 | tr '\n' ' ' | cut -c1-160; }

require_device() {
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    "$ADB" get-state 2>/dev/null | grep -q device && return 0
    sleep 6
  done
  fail "emulator is not online"
}

shoot() {
  require_device
  "$ADB" shell screencap -p /sdcard/p2.png >/dev/null 2>&1
  "$ADB" pull /sdcard/p2.png "docs/shots/p2/$1.png" >/dev/null 2>&1
  local size; size=$(stat -c%s "docs/shots/p2/$1.png" 2>/dev/null || echo 0)
  [ "$size" -gt 5000 ] || fail "docs/shots/p2/$1.png is $size bytes"
  echo "  -> docs/shots/p2/$1.png ($size bytes)"
  echo "     OCR: $(ocr "docs/shots/p2/$1.png")"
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

trace() { # trace <name> <grep-regex> - full player log per step to a file, so a truncated
          # console (the harness only returns the tail) cannot hide evidence
  local f="docs/shots/p2/trace-$1.txt"
  "$ADB" logcat -d | grep -E '\[TMovies\]' | sed 's/.*\[TMovies\] //' > "$f"
  echo "  (full trace: $f, $(wc -l < "$f") lines)"
  grep -E "$2" "$f"
}

# ── 1. source switching mid-playback + the UI hide timer + server override ──
run_route p2-switch /player/1399/tv 55 \
  --dart-define=START_ROUTE=/player/1399/tv \
  --dart-define=RESUME_OVERRIDE=Always \
  --dart-define=PLAYER_SWITCH_DEMO=true \
  --dart-define=PLAYER_SERVER=Beta
echo "--- player trace (switch run) ---"
trace switch "URL built|URL rebuilt|load start|load stop|hide timer|auto-hidden|episode cache|SWITCH DEMO|episode label|resume decision"
echo "--- reveal the top bar (tap) and screenshot it ---"
"$ADB" shell input tap 270 400
sleep 1
shoot p2-player-topbar

# ── 2. episode finished -> next episode URL ─────────────────────────────────
run_route p2-autonext /player/1399/tv 55 \
  --dart-define=START_ROUTE=/player/1399/tv \
  --dart-define=RESUME_OVERRIDE=Always \
  --dart-define=PLAYER_AUTONEXT_DEMO=true
echo "--- player trace (auto-advance run) ---"
trace autonext "URL built|URL rebuilt|auto-advance|AUTONEXT DEMO|continue_watching upserted|episode cache|episode label|load start|load stop"

# ── 3. failure fallback Vidfast -> Vidcore ──────────────────────────────────
run_route p2-fallback /player/27205/movie 40 \
  --dart-define=START_ROUTE=/player/27205/movie \
  --dart-define=PLAYER_FALLBACK_DEMO=true
echo "--- player trace (fallback run) ---"
trace fallback "URL built|URL rebuilt|FALLBACK DEMO|source fallback|load start|load stop|webview error"

echo "=== done ==="
ls -l docs/shots/p2/ 2>/dev/null
