"""Subset the SF Pro OTFs to the Latin + punctuation set the app renders.

Ten full-weight OTFs would add ~26 MB to the APK; the UI only ever draws Latin,
digits, currency, the middle dot and a star, so the shipped files come out at a
fraction of that. Run from the project root.
"""
import glob
import os
import subprocess
import sys

SRC = r"C:\Users\user\Downloads\Compressed\San-Francisco-Pro-Fonts-master\San-Francisco-Pro-Fonts-master"
DST = r"C:\Users\user\Downloads\mobiesforapp\tmovies_flutter\assets\fonts\sfpro"

UNICODES = ",".join([
    "U+0020-007E",   # basic latin
    "U+00A0-00FF",   # latin-1 (·, accents)
    "U+2010-205E",   # general punctuation, quotes, bullets
    "U+20A0-20BF",   # currency
    "U+2122",        # trademark
    "U+2605",        # star
])

WEIGHTS = ["Regular", "Medium", "Semibold", "Bold", "Heavy", "Black"]
FAMILIES = [("Text", "SFProText"), ("Display", "SFProDisplay")]

os.makedirs(DST, exist_ok=True)
total = 0
for family, prefix in FAMILIES:
    for w in WEIGHTS:
        src = os.path.join(SRC, f"SF-Pro-{family}-{w}.otf")
        dst = os.path.join(DST, f"{prefix}-{w}.otf")
        r = subprocess.run(
            [sys.executable, "-m", "fontTools.subset", src,
             f"--unicodes={UNICODES}",
             "--layout-features=*",
             "--drop-tables+=DSIG",
             f"--output-file={dst}"],
            capture_output=True, text=True)
        if r.returncode != 0:
            print("FAIL", src, r.stderr[-300:])
            continue
        size = os.path.getsize(dst)
        total += size
        print(f"{os.path.basename(dst):28s} {size/1024:7.1f} KB")

print(f"\ntotal {total/1024/1024:.2f} MB")
