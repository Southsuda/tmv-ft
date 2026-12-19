#!/usr/bin/env bash
# TV port — P5b evidence run (Live TV: portal list, two-pane, channel playback).
#
# Depends on the device having at least one verified portal or M3U playlist. On a
# fresh AVD the run first triggers "Find more sources" (the Cloud Vault scrape),
# which is exactly the path a new TV install takes.
#
# Asserts:
#   1. Live TV opens from the rail with something focused (the bug this found:
#      the screen used to open with no focus at all, so OK did nothing)
#   2. the scrape fills a portal list and it is focusable
#   3. opening a portal produces the two-pane: groups left (with a channel
#      count) and channels right, first channel focused
#   4. OK on a channel opens LivePlayerScreen (`tv livetv: playing …`)
#
# Usage: tool/tv_p5b_evidence.sh [serial]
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

say "launch, then rail -> Live TV"
"$ADB" -s "$SER" logcat -c
"$ADB" -s "$SER" shell am force-stop com.tmovies.flutter
"$ADB" -s "$SER" shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity >/dev/null 2>&1
for _ in $(seq 1 60); do
  "$ADB" -s "$SER" logcat -d 2>/dev/null | grep -qa "form factor:" && break
  sleep 2
done
sleep 8
key 21; sleep 1.2
key 20; sleep 0.8
key 23; sleep 10

if "$ADB" -s "$SER" logcat -d | grep -qa "tv focus: livetv:\|tv focus: livetv:portal"; then
  pass "Live TV opened with focus ($(grep -oa 'tv focus: livetv:[^ ]*' <<< "$("$ADB" -s "$SER" logcat -d)" | tail -1))"
else
  fail "Live TV opened with nothing focused"
fi

say "portal list (scrape if the device has none)"
if ! "$ADB" -s "$SER" logcat -d | grep -qa "livetv:portal:"; then
  key 23; sleep 35     # "Find more sources"
fi
if "$ADB" -s "$SER" logcat -d | grep -qa "livetv:portal:"; then
  pass "portal list rendered"
else
  fail "no portals on this device (scrape returned nothing)"
fi
shot p5b_01_portals
ocr p5b_01_portals > "$OUT/p5b_01_portals.txt"

say "open a portal -> two-pane"
key 20; sleep 1        # first portal row
key 23; sleep 30       # Xtream login + categories + streams
shot p5b_02_pane
ocr p5b_02_pane > "$OUT/p5b_02_pane.txt"
if grep -qiE "[0-9]+ channels" "$OUT/p5b_02_pane.txt"; then
  pass "two-pane rendered: $(grep -oiE '[0-9]+ channels' <<< "$(cat "$OUT/p5b_02_pane.txt")" | head -1)"
else
  fail "no channel count — two-pane did not render"
fi
if grep -qiE "all channels|sports|news|general" "$OUT/p5b_02_pane.txt"; then
  pass "group pane present"
else
  fail "no groups in the left pane"
fi
F=$("$ADB" -s "$SER" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1; "$ADB" -s "$SER" shell cat /sdcard/ui.xml | tr '>' '\n' | grep 'focused="true"' | grep -oE 'content-desc="[^"]+"' | head -1)
[ -n "$F" ] && pass "first channel focused ($F)" || fail "nothing focused in the two-pane"

say "play a channel"
"$ADB" -s "$SER" logcat -c
key 23; sleep 16
if "$ADB" -s "$SER" logcat -d | grep -qa "tv livetv: playing"; then
  pass "LivePlayerScreen opened: $(grep -oa 'tv livetv: playing .*' <<< "$("$ADB" -s "$SER" logcat -d)" | head -1)"
else
  fail "channel did not open"
fi

say "result"
[ "$FAILED" = "0" ] && echo "ALL P5b CHECKS PASSED" || echo "SOME P5b CHECKS FAILED"
exit "$FAILED"
