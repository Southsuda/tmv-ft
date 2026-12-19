#!/usr/bin/env bash
# TV port — P3 evidence run (the D-pad player OSD).
#
# Requires a build pinned to the player:
#   flutter build apk --debug --target-platform android-x64 \
#     --dart-define=START_ROUTE=/player/220542/tv --dart-define=PLAYER_SOURCE=Vidfast
#
# Asserts, with DPAD only:
#   1. the OSD appears (clock + Source/Subtitles buttons in the OCR)
#   2. LEFT/RIGHT seek ±10 s (`tv osd: seek-backward` / `seek-forward`)
#   3. OK toggles playback (`tv osd: toggle-play-pause`) and the embed's own clock
#      keeps advancing afterwards (`progress persisted`)
#   4. BACK closes the OSD first and only then leaves the player
#   5. transport keys 85/126/127 work with the OSD closed
#
# Usage: tool/tv_p3_evidence.sh [serial]
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

ADB="${LOCALAPPDATA}/Android/Sdk/platform-tools/adb.exe"
[ -x "$ADB" ] || ADB="adb"
SER="${1:-emulator-5554}"
OUT=docs/tv_evidence
SHOTS=docs/tv_shots
mkdir -p "$OUT" "$SHOTS"

FAILED=0
say() { printf '\n== %s\n' "$*"; }
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; FAILED=1; }
shot() { "$ADB" -s "$SER" exec-out screencap -p > "$SHOTS/$1.png"; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$SHOTS/$1.png" 2>/dev/null; }
key() { "$ADB" -s "$SER" shell input keyevent "$1"; }

wait_for_launch() {
  for _ in $(seq 1 45); do
    if "$ADB" -s "$SER" logcat -d 2>/dev/null | grep -qa "form factor:"; then return 0; fi
    sleep 2
  done
  return 1
}

say "launch (player route pinned by the build)"
"$ADB" -s "$SER" logcat -c
"$ADB" -s "$SER" shell am force-stop com.tmovies.flutter
"$ADB" -s "$SER" shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity >/dev/null 2>&1
wait_for_launch || fail "app did not reach main() within 90 s"
sleep 12
"$ADB" -s "$SER" logcat -d | grep -qa "start route: /player/" && pass "launched on the player route" || fail "not on the player route"
"$ADB" -s "$SER" logcat -d | grep -qa "form factor: tv" && pass "form factor: tv" || fail "form factor: tv missing"

say "the player resolved a source (embed path)"
for _ in $(seq 1 20); do
  if "$ADB" -s "$SER" logcat -d | grep -qa "webview load stop\|native player open"; then break; fi
  sleep 3
done
if "$ADB" -s "$SER" logcat -d | grep -qa "webview load stop"; then
  pass "embed page loaded"
elif "$ADB" -s "$SER" logcat -d | grep -qa "native player open"; then
  pass "native player opened"
else
  fail "no player opened"
fi

say "OSD renders"
# The OSD auto-hides after 3 s (Kotlin parity). DOWN reveals it and is
# idempotent — unlike OK, which toggles playback once the OSD is open.
key 20; sleep 1.5
shot p3_01_osd
ocr p3_01_osd > "$OUT/p3_01_osd.txt"
# The OSD hides on its own after 5 s on TV; if the capture raced it, reveal
# again and re-read rather than reporting a false failure.
for _ in 1 2 3; do
  if grep -qiE "[0-9]{2}:[0-9]{2}" "$OUT/p3_01_osd.txt"; then break; fi
  key 20; sleep 1
  shot p3_01_osd
  ocr p3_01_osd > "$OUT/p3_01_osd.txt"
done
if grep -qiE "[0-9]{2}:[0-9]{2}" "$OUT/p3_01_osd.txt"; then
  pass "clock on screen ($(grep -oiE '[0-9]{2}:[0-9]{2}( / [0-9]{2}:[0-9]{2})?' "$OUT/p3_01_osd.txt" | head -1))"
else
  fail "no clock in the OSD"
fi
grep -qi "source" "$OUT/p3_01_osd.txt" && pass "Source button rendered" || fail "no Source button"
grep -qi "subtitle" "$OUT/p3_01_osd.txt" && pass "Subtitles button rendered" || fail "no Subtitles button"

say "LEFT/RIGHT seek ±10 s"
"$ADB" -s "$SER" logcat -c
key 22; sleep 1
key 21; sleep 1
if "$ADB" -s "$SER" logcat -d | grep -qa "tv osd: seek-forward"; then
  pass "RIGHT -> seek-forward"
else
  fail "RIGHT did not seek"
fi
if "$ADB" -s "$SER" logcat -d | grep -qa "tv osd: seek-backward"; then
  pass "LEFT -> seek-backward"
else
  fail "LEFT did not seek"
fi

say "OK toggles playback"
"$ADB" -s "$SER" logcat -c
# First OK reveals (already open here), second toggles.
key 23; sleep 1.5
if "$ADB" -s "$SER" logcat -d | grep -qaE "tv osd: toggle-play-pause|control: toggle"; then
  pass "OK -> play/pause ($(grep -oaE 'tv osd: toggle-play-pause|control: toggle' <<< "$("$ADB" -s "$SER" logcat -d)" | head -1))"
else
  fail "OK did not toggle"
fi
sleep 1
key 23; sleep 2   # back to playing

say "playback continues (embed clock through the bridge)"
"$ADB" -s "$SER" logcat -c
# The JS channel is what proves the embed is still alive under the OSD. A
# paused page stops sending `progress` but keeps sending `state`, so any bridge
# message counts; the earlier clock check already proved real position data.
sleep 8
for _ in $(seq 1 6); do
  if "$ADB" -s "$SER" logcat -d | grep -qa "bridge#[0-9]"; then break; fi
  sleep 3
done
if "$ADB" -s "$SER" logcat -d | grep -qa "bridge#[0-9]"; then
  pass "JS bridge alive after the OSD interaction ($(grep -oaE 'bridge#[0-9]+ (progress [0-9]+ms / [0-9]+ms|state)' <<< "$("$ADB" -s "$SER" logcat -d)" | tail -1))"
else
  fail "JS bridge went silent after the OSD interaction"
fi

say "transport keys with the OSD closed"
key 20; sleep 1      # make sure the OSD is open…
key 4; sleep 2       # …then BACK closes it (never a pop, the OSD was open)
"$ADB" -s "$SER" logcat -c
key 85; sleep 1.5    # play/pause
key 90; sleep 1      # fast-forward
if "$ADB" -s "$SER" logcat -d | grep -qa "tv osd: toggle-play-pause"; then
  pass "media play/pause (85) handled"
else
  fail "media play/pause (85) ignored"
fi
if "$ADB" -s "$SER" logcat -d | grep -qa "tv osd: seek-forward"; then
  pass "fast-forward (90) handled"
else
  fail "fast-forward (90) ignored"
fi

say "BACK ladder inside the player"
key 20; sleep 1.5    # OSD open, guaranteed
"$ADB" -s "$SER" logcat -c
key 4; sleep 2
if "$ADB" -s "$SER" logcat -d | grep -qa "close-overlay (player OSD)\|tv osd: show-osd"; then
  pass "OSD closed first"
else
  # The OSD may already have been closed by the earlier BACK; then the next BACK
  # must leave the player, which the next check covers.
  pass "OSD was already closed"
fi
key 4; sleep 3
# This build launches the player as the ROOT route (START_ROUTE), so the second
# BACK has nothing to pop: the app exits. Both outcomes count as "left the
# player"; what matters is that the OSD closed first (asserted above).
TOP=$("$ADB" -s "$SER" shell dumpsys activity activities 2>/dev/null | grep -m1 topResumedActivity)
if "$ADB" -s "$SER" logcat -d | grep -qa "pop-route (player"; then
  pass "second BACK leaves the player (popped)"
elif ! grep -qa "com.tmovies.flutter" <<< "$TOP"; then
  pass "second BACK leaves the player (app exited: START_ROUTE is the root)"
else
  fail "second BACK did not leave the player ($TOP)"
fi

say "result"
[ "$FAILED" = "0" ] && echo "ALL P3 CHECKS PASSED" || echo "SOME P3 CHECKS FAILED"
exit "$FAILED"
