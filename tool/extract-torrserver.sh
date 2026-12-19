#!/usr/bin/env bash
# Re-extract the TorrServer engine from a PlayTorrio APK.
#
# Why an APK is the source: PlayTorrio ships TorrServer (Go, GPL-3.0) as
# `lib/<abi>/libtorrserver.so` — a native lib slot is the only place an APK can
# carry a file that Android extracts with the exec bit. The plugin that used to
# download this binary (`ayman708-UX/torrserver_flutter`) is gone: repo and
# release assets both 404, so the APK is the reproducible source we have.
#
# Usage: tool/extract-torrserver.sh /path/to/playtorrio.apk [abi]
set -euo pipefail

APK="${1:?usage: $0 <playtorrio.apk> [arm64-v8a|x86_64]}"
ABI="${2:-arm64-v8a}"
DEST="$(cd "$(dirname "$0")/.." && pwd)/android/app/src/main/jniLibs/${ABI}"

mkdir -p "$DEST"
python - "$APK" "$ABI" "$DEST/libtorrserver.so" <<'PY'
import hashlib, shutil, sys, zipfile

apk, abi, out = sys.argv[1], sys.argv[2], sys.argv[3]
member = f"lib/{abi}/libtorrserver.so"
with zipfile.ZipFile(apk) as z, z.open(member) as src, open(out, "wb") as dst:
    shutil.copyfileobj(src, dst)
digest = hashlib.sha256(open(out, "rb").read()).hexdigest()
print(f"{member} -> {out}")
print(f"sha256 {digest}")
PY

echo "Now update android/app/src/main/jniLibs/README.md with the SHA-256 above."
