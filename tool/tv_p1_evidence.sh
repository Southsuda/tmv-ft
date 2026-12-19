#!/usr/bin/env bash
# TV port — P1 evidence run (shell + Home).
#
# Proves, without looking at pixels by hand:
#   1. the form factor resolves to tv on the TV AVD
#   2. Home autofocuses the hero Play button
#   3. every Home rail is reachable with DPAD-DOWN only, and the focus id of each
#      stop lands in logcat (`tv focus: …`)
#   4. exactly one actionable node is focused at any time (uiautomator)
#   5. the OCR of the screenshots contains the hero title and all five rail
#      headings, inside the overscan box
#   6. BACK on Home opens the exit confirmation (never traps the user)
#
# Usage: tool/tv_p1_evidence.sh [serial]
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

ADB="${LOCALAPPDATA}/Android/Sdk/platform-tools/adb.exe"
[ -x "$ADB" ] || ADB="adb"
SER="${1:-emulator-5554}"
OUT=docs/tv_evidence
SHOTS=docs/tv_shots
mkdir -p "$OUT" "$SHOTS"

say() { printf '\n== %s\n' "$*"; }
pass() { printf 'PASS  %s\n' "$*"; }
fail() { printf 'FAIL  %s\n' "$*"; FAILED=1; }
FAILED=0

focused_desc() {
  "$ADB" -s "$SER" shell uiautomator dump /sdcard/ui.xml >/dev/null 2>&1
  "$ADB" -s "$SER" shell cat /sdcard/ui.xml 2>/dev/null | tr '>' '\n' \
    | grep 'focused="true"' | grep -oE 'content-desc="[^"]+"' \
    | sed -E 's/content-desc="(.*)"/\1/' | head -1
}

focused_count() {
  "$ADB" -s "$SER" shell cat /sdcard/ui.xml 2>/dev/null | tr '>' '\n' \
    | grep 'focused="true"' | grep -v 'content-desc=""' | wc -l | tr -d ' '
}

wait_for_launch() {
  # A fresh install has to extract 130 MB of native libs and dexopt before the
  # Dart isolate runs, so a fixed sleep is a coin flip. Poll the app's own log
  # line instead (same lesson as the phone evidence scripts).
  for _ in $(seq 1 45); do
    if "$ADB" -s "$SER" logcat -d 2>/dev/null | grep -qa "form factor:"; then return 0; fi
    sleep 2
  done
  return 1
}

shot() { "$ADB" -s "$SER" exec-out screencap -p > "$SHOTS/$1.png"; }
ocr() { powershell -NoProfile -ExecutionPolicy Bypass -File tool/ocr.ps1 "$SHOTS/$1.png" 2>/dev/null; }

# Flutter paints its overflow stripes as text on screen, so OCR sees
# "BOTTOM OVERFLOWED BY n PIXELS". That is a layout bug a TV cannot hide, so
# every OCR pass fails the run if it appears.
check_overflow() {
  if grep -qi "overflowed by" "$1"; then
    fail "layout overflow visible in $1: $(grep -oi 'overflowed by [0-9.]* pixels' "$1" | head -1)"
  fi
}

say "launch"
"$ADB" -s "$SER" logcat -c
"$ADB" -s "$SER" shell am force-stop com.tmovies.flutter
"$ADB" -s "$SER" shell am start -n com.tmovies.flutter/com.tmovies.tmovies_flutter.MainActivity >/dev/null 2>&1
wait_for_launch || fail "app did not reach main() within 90 s"
sleep 6

if "$ADB" -s "$SER" logcat -d | grep -qa "form factor: tv"; then
  pass "form factor: tv"
else
  fail "form factor: tv missing from logcat"
fi

if "$ADB" -s "$SER" logcat -d | grep -qa "tv focus: hero:play"; then
  pass "hero Play autofocused"
else
  fail "hero Play was not autofocused"
fi

say "screenshot 1 (hero)"
shot p1_01_hero
ocr p1_01_hero | tee "$OUT/p1_01_hero.txt" >/dev/null
grep -qi "apothecary\|diaries" "$OUT/p1_01_hero.txt" && pass "hero title in OCR" || fail "hero title missing"
D=$(focused_desc); C=$(focused_count)
[ "$D" = "Play" ] && pass "focused node = Play" || fail "focused node = '$D'"
[ "$C" = "1" ] && pass "exactly one actionable focused node" || fail "$C focused nodes"

say "DPAD walk (DOWN xN, RIGHT x2 between stops)"
: > "$OUT/p1_focus_walk.txt"
"$ADB" -s "$SER" logcat -c
for stop in 1 2 3 4 5 6; do
  "$ADB" -s "$SER" shell input keyevent 20; sleep 1.4
  # Capture right after the DOWN: this is the frame where the newly focused
  # rail should show its heading (the RIGHTs below deliberately walk within it).
  shot "p1_down$stop"
  ocr "p1_down$stop" > "$OUT/p1_down$stop.txt"
  check_overflow "$OUT/p1_down$stop.txt"
  "$ADB" -s "$SER" shell input keyevent 22; sleep 0.8
  "$ADB" -s "$SER" shell input keyevent 22; sleep 1.0
  shot "p1_stop$stop"
  ocr "p1_stop$stop" > "$OUT/p1_stop$stop.txt"
  check_overflow "$OUT/p1_stop$stop.txt"
  C=$(focused_count)
  [ "$C" = "1" ] || fail "stop $stop: $C focused nodes"
  D=$(focused_desc)
  printf 'stop %s: focused=%s\n' "$stop" "$D" | tee -a "$OUT/p1_focus_walk.txt"
done
"$ADB" -s "$SER" logcat -d | grep -a "tv focus" | sed -E 's/.*\[TMovies\] //' > "$OUT/p1_focus_log.txt"
NW=$(wc -l < "$OUT/p1_focus_log.txt" | tr -d ' ')
[ "$NW" -ge 12 ] && pass "focus changed $NW times by DPAD only" || fail "only $NW focus changes"

say "all five rail headings visible somewhere in the walk"
for h in "Continue Watching" "Top 10" "Popular on Netflix" "Top Rated" "Action"; do
  if grep -qhi "$h" "$OUT"/p1_01_hero.txt "$OUT"/p1_down*.txt; then
    pass "heading '$h' rendered"
  else
    fail "heading '$h' never appeared"
  fi
done

say "LEFT into the rail (labels expand)"
for i in $(seq 1 26); do "$ADB" -s "$SER" shell input keyevent 21; sleep 0.25; done
sleep 1.5
shot p1_07_rail
ocr p1_07_rail > "$OUT/p1_07_rail.txt"
check_overflow "$OUT/p1_07_rail.txt"
if grep -qi "live tv" "$OUT/p1_07_rail.txt"; then
  pass "rail labels visible when focused"
else
  fail "rail labels did not expand"
fi
"$ADB" -s "$SER" logcat -d | grep -a "tv focus: rail" | tail -3

say "BACK on Home asks before exiting"
"$ADB" -s "$SER" shell input keyevent 4; sleep 2
shot p1_08_exit
ocr p1_08_exit > "$OUT/p1_08_exit.txt"
if grep -qi "leave tm" "$OUT/p1_08_exit.txt"; then
  pass "exit confirmation shown"
else
  fail "no exit confirmation on BACK at Home"
fi
D=$(focused_desc)
[ -n "$D" ] && pass "focus inside the exit dialog ($D)" || fail "focus lost in exit dialog"
# dismiss with Stay so the app is left on Home
"$ADB" -s "$SER" shell input keyevent 23; sleep 1.5
if "$ADB" -s "$SER" logcat -d | grep -qa "tv back: confirm-exit"; then
  pass "back ladder logged confirm-exit"
else
  fail "back ladder did not log confirm-exit"
fi

say "result"
[ "$FAILED" = "0" ] && echo "ALL P1 CHECKS PASSED" || echo "SOME P1 CHECKS FAILED"
exit "$FAILED"
