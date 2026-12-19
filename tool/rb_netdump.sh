#!/usr/bin/env bash
# Dump the device's TCP/UDP sockets, decode them, and show only the ones owned by
# one uid — the tool that answers "how does RBTV+ reach a /super/ feed?":
#   * TCP :80  to 163.181.x  -> plain HTTP (then capture the Referer)
#   * TCP :1935 to 163.181.x -> RTMP
#   * UDP + a 127.0.0.1 listener -> the SwarmCloud P2P engine
#
# Usage: tool/rb_netdump.sh <serial> [uid] [label]
#   Requires root on the device (`su -c`), otherwise /proc/net/tcp only shows
#   shell-owned sockets and the output is a false negative.
set -u
ADB="${ADB:-$LOCALAPPDATA/Android/Sdk/platform-tools/adb.exe}"
SERIAL="${1:?usage: rb_netdump.sh <serial> [uid] [label]}"
UID_FILTER="${2:-}"
LABEL="${3:-dump}"
OUT="${TMPDIR:-$LOCALAPPDATA/Temp}/rb_net_${LABEL}_$(date +%H%M%S).txt"

rooted=$("$ADB" -s "$SERIAL" shell 'su -c id 2>/dev/null' | tr -d '\r')
if ! printf '%s' "$rooted" | grep -q 'uid=0'; then
  echo "WARNING: no root on $SERIAL ('$rooted') — sockets of other apps will be invisible." >&2
fi

"$ADB" -s "$SERIAL" shell 'su -c "cat /proc/net/tcp; echo ===TCP6; cat /proc/net/tcp6; echo ===UDP; cat /proc/net/udp; echo ===UDP6; cat /proc/net/udp6"' > "$OUT" 2>/dev/null ||
  "$ADB" -s "$SERIAL" shell 'cat /proc/net/tcp; echo ===TCP6; cat /proc/net/tcp6; echo ===UDP; cat /proc/net/udp; echo ===UDP6; cat /proc/net/udp6' > "$OUT"

OUT_WIN="$(cygpath -w "$OUT" 2>/dev/null || printf '%s' "$OUT")"
python - "$OUT_WIN" "$UID_FILTER" <<'PY'
import sys, socket, struct

path, uid_filter = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else '')
section = 'tcp'
def addr(hexpair, v6=False):
    raw = bytes.fromhex(hexpair)
    if v6:
        # /proc prints four little-endian 32-bit words
        words = b''.join(raw[i:i+4][::-1] for i in range(0, 16, 4))
        try:
            return socket.inet_ntop(socket.AF_INET6, words)
        except OSError:
            return hexpair
    return socket.inet_ntop(socket.AF_INET, raw[::-1])

rows = []
for line in open(path, errors='replace'):
    line = line.rstrip('\n')
    if line.startswith('==='):
        section = line[3:].lower()
        continue
    parts = line.split()
    if len(parts) < 10 or not parts[0].endswith(':'):
        continue
    try:
        local_hex, local_port = parts[1].split(':')
        rem_hex, rem_port = parts[2].split(':')
        st, uid = parts[3], parts[7]
    except (IndexError, ValueError):
        continue
    if uid_filter and uid != uid_filter:
        continue
    v6 = section.endswith('6')
    lport, rport = int(local_port, 16), int(rem_port, 16)
    if rport == 0 and parts[2].startswith('00000000'):
        state = 'LISTEN'
    else:
        state = {'01': 'ESTAB', '02': 'SYN_SENT', '06': 'TIME_WAIT', '07': 'CLOSE', '0A': 'LISTEN'}.get(st, st)
    rows.append((section, addr(local_hex, v6), lport, addr(rem_hex, v6), rport, state, uid))

if not rows:
    print(f'no sockets{" for uid " + uid_filter if uid_filter else ""}')
for s, lh, lp, rh, rp, st, uid in sorted(rows, key=lambda r: (r[0], r[4])):
    print(f'{s:5} uid={uid:>6} {st:9} {lh}:{lp} -> {rh}:{rp}')
PY
echo "raw dump: $OUT"
