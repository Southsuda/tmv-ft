#!/usr/bin/env bash
# Watch one app's sockets on a device and print the ones that matter for the
# /super/ question: connections to the Tengine CDN (163.181.*), RTMP (1935),
# and any localhost listener (the SwarmCloud proxy).
#
# Usage: tool/rb_watch.sh <serial> <package> [seconds] [interval]
set -u
ADB="${ADB:-$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe}"
SERIAL="${1:?usage: rb_watch.sh <serial> <package> [seconds] [interval]}"
PKG="${2:?package}"
SECS="${3:-45}"
EVERY="${4:-2}"
PATTERN='163\.181\.|:1935|127\.0\.0\.1|:80 '

uid=$("$ADB" -s "$SERIAL" shell "pm list packages -U | grep '$PKG'" | sed -n 's/.*uid:\([0-9]*\).*/\1/p' | tr -d '\r')
if [ -z "$uid" ]; then echo "package $PKG not installed on $SERIAL" >&2; exit 2; fi
echo "watching uid $uid ($PKG) on $SERIAL for ${SECS}s"
end=$(( $(date +%s) + SECS ))
while [ "$(date +%s)" -lt "$end" ]; do
  ts=$(date +%H:%M:%S)
  out=$(bash "$(dirname "$0")/rb_netdump.sh" "$SERIAL" "$uid" watch 2>/dev/null | grep -E "$PATTERN")
  [ -n "$out" ] && printf '%s\n' "$out" | sed "s/^/[$ts] /"
  sleep "$EVERY"
done
