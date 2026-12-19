#!/usr/bin/env bash
# TV port — P5 evidence run (Sports on TV: grid, filters, feed dialog, player).
#
# Drives the shell with DPAD only:
#   Home -> rail -> Sports -> a match card -> feed dialog -> player
#
# Asserts:
#   1. the sports grid renders with matches and the server/status/category
#      filters are on screen (OCR)
#   2. focus lands on a match card after DPAD-DOWN out of the chip rows
#   3. OK on a card resolves feeds and opens a focusable dialog whose first
#      choice is focused (the bug this run found: no focus = dead dialog)
#   4. picking a feed opens the sports player
#
# Usage: tool/tv_p5_evidence.sh [serial]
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
focused_desc() {
  "$ADB" -s "$SER" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  "$ADB" -s "$SER" shell cat /sdcard/ui.xml 2>/dev/null | tr '>' '\n' \
    | grep 'focused="true"' | grep -oE 'content-desc="[^"]+"' \
    | sed -E 's/content-desc="(.*)"/\1/' | head -1
}

say "launch and walk to Sports"
"$ADB" -s "$SER" logcat -c
"$ADB" -s "$SER" shell am force-stop com.tmovies.flutter
"$ADB" -s "$SER" shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity >/dev/null 2>&1
# A first launch after install has to dexopt ~130 MB of native libs; poll for the
# app's own log line (up to 3 minutes) AND for it to actually be the resumed
# activity, because driving keys at the launcher looks exactly like a broken UI.
ok=0
for _ in $(seq 1 90); do
  if "$ADB" -s "$SER" logcat -d 2>/dev/null | grep -qa "form factor:"; then ok=1; break; fi
  sleep 2
done
[ "$ok" = "1" ] && pass "app reached main()" || fail "app did not reach main() in 180 s"
sleep 10
TOP=$("$ADB" -s "$SER" shell dumpsys activity activities 2>/dev/null | grep -m1 topResumedActivity)
grep -qa "com.tmovies.flutter" <<< "$TOP" && pass "app is the resumed activity" || fail "app is not resumed: $TOP"
key 21; sleep 1                 # latch into the rail
key 20; sleep 0.6               # Home -> Live TV
key 20; sleep 0.6               # Live TV -> Sports
key 23; sleep 14                # open
"$ADB" -s "$SER" logcat -d | grep -qa "sports:event:" && pass "sports grid mounted" || fail "grid never mounted"

say "grid + filters"
shot p5_01_sports
ocr p5_01_sports > "$OUT/p5_01_sports.txt"
grep -qi "sports" "$OUT/p5_01_sports.txt" && pass "Sports header" || fail "no Sports header"
grep -qiE "all sports|live|upcoming" "$OUT/p5_01_sports.txt" && pass "status/category filters rendered" || fail "no filters"
if grep -qiE "[0-9]+ matches" "$OUT/p5_01_sports.txt"; then
  pass "match count on screen: $(grep -oiE '[0-9]+ matches' <<< "$(cat "$OUT/p5_01_sports.txt")" | head -1)"
else
  fail "no match count"
fi

say "focus reaches a card (DOWN out of the chip rows)"
for i in 1 2 3 4 5; do
  key 20; sleep 0.7
  if "$ADB" -s "$SER" logcat -d | grep -qa "tv focus: sports:event:"; then break; fi
done
if "$ADB" -s "$SER" logcat -d | grep -qa "tv focus: sports:event:"; then
  pass "card focused: $(grep -oa 'tv focus: sports:event:[^ ]*' <<< "$("$ADB" -s "$SER" logcat -d)" | tail -1)"
else
  fail "focus never reached a match card"
fi

say "OK resolves feeds into a focusable dialog"
key 23; sleep 16
shot p5_02_feed
ocr p5_02_feed > "$OUT/p5_02_feed.txt"
if grep -qiE "stream [0-9]|stream \(" "$OUT/p5_02_feed.txt" || grep -qi "no feeds" "$OUT/p5_02_feed.txt"; then
  pass "feed dialog opened"
else
  # A single playable feed skips the dialog by design: then the player must be up.
  if "$ADB" -s "$SER" logcat -d | grep -qa "sports player\|tv sports: playing"; then
    pass "single feed went straight to the player"
  else
    fail "neither a feed dialog nor a player"
  fi
fi
D=$(focused_desc)
[ -n "$D" ] && pass "dialog has focus ($D)" || fail "dialog opened with nothing focused"

say "pick a feed -> sports player"
key 23; sleep 16
if "$ADB" -s "$SER" logcat -d | grep -qa "tv sports: playing\|sports player"; then
  pass "player opened"
else
  shot p5_03_player
  ocr p5_03_player > "$OUT/p5_03_player.txt"
  if grep -qiE "stream|live|feed" "$OUT/p5_03_player.txt"; then
    pass "player surface rendered"
  else
    fail "player did not open"
  fi
fi

say "result"
[ "$FAILED" = "0" ] && echo "ALL P5 CHECKS PASSED" || echo "SOME P5 CHECKS FAILED"
exit "$FAILED"
