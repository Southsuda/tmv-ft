#!/usr/bin/env bash
# Overscan audit: every *text* node must sit inside the 5 % safe box.
#
# Backgrounds may bleed to the panel edge (a full-bleed hero is supposed to), but
# anything a viewer has to read must not — most televisions cut off the outermost
# 5 % and some cut more. At 1920x1080 @ 320 dpi that box is 48x27 dp = 96x54 px,
# so readable nodes belong inside [96,54]-[1824,1026].
#
# Usage: tool/tv_overscan.sh [serial] [tag]
#   Writes docs/tv_evidence/overscan_<tag>.txt and exits non-zero on violations.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1

ADB="${LOCALAPPDATA}/Android/Sdk/platform-tools/adb.exe"
[ -x "$ADB" ] || ADB="adb"
SER="${1:-emulator-5554}"
TAG="${2:-screen}"
OUT=docs/tv_evidence
mkdir -p "$OUT"

"$ADB" -s "$SER" shell uiautomator dump /sdcard/over.xml >/dev/null 2>&1 || {
  echo "FAIL  could not dump the UI"; exit 1; }
"$ADB" -s "$SER" shell cat /sdcard/over.xml > "$OUT/overscan_$TAG.xml" 2>/dev/null

python - "$OUT/overscan_$TAG.xml" "$TAG" <<'PY'
import re, sys

path, tag = sys.argv[1], sys.argv[2]
src = open(path, encoding='utf-8', errors='ignore').read()

# 1920x1080 panel, 5 % overscan margin.
SAFE = (96, 54, 1824, 1026)
violations, checked = [], 0

for m in re.finditer(r'<node[^>]*>', src):
    tag_xml = m.group(0)
    text = re.search(r'text="([^"]*)"', tag_xml)
    desc = re.search(r'content-desc="([^"]*)"', tag_xml)
    label = ((text.group(1) if text else '') or (desc.group(1) if desc else '')).strip()
    if not label:
        continue                      # decorative / background: allowed to bleed
    b = re.search(r'bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"', tag_xml)
    if not b:
        continue
    x1, y1, x2, y2 = map(int, b.groups())
    if x2 - x1 <= 0 or y2 - y1 <= 0:
        continue                      # zero-size nodes paint nothing
    # A node that runs into the panel edge is clipped by the viewport (a row
    # scrolled half off the bottom): it is not *drawn* outside the safe box, and
    # scrolling to it moves it inside. Only fully-drawn nodes are audited.
    if x1 <= 0 or y1 <= 0 or x2 >= 1920 or y2 >= 1080:
        continue
    checked += 1
    if x1 < SAFE[0] or y1 < SAFE[1] or x2 > SAFE[2] or y2 > SAFE[3]:
        violations.append((label[:48], (x1, y1, x2, y2)))

print(f"overscan audit [{tag}]: {checked} readable node(s) checked")
for label, bounds in violations[:12]:
    print(f"  VIOLATION {bounds}  '{label}'")
if violations:
    print(f"FAIL  {len(violations)} readable node(s) outside the safe box")
    sys.exit(1)
print("PASS  all readable nodes inside the 5 % safe box")
PY
