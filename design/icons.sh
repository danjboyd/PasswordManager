#!/bin/sh
# Makes every size of Vault's icon from two drawings: desktop/package/vault.svg
# for Linux and Windows, and design/icon-apple.svg for the iPhone and the Mac.
# Needs rsvg-convert and ImageMagick. The results are kept in git, since GitHub's
# machines don't have both.
set -eu
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT

for n in 16 24 32 48 64 256; do rsvg-convert -w $n -h $n desktop/package/vault.svg -o "$T/$n.png"; done
python3 - "$T" desktop/package/windows/vault.ico <<'PY'
# An .ico with a PNG for each size, as Windows has read them since Vista.
import struct, sys
sizes = [16, 24, 32, 48, 64, 256]
files = [open(f"{sys.argv[1]}/{n}.png", "rb").read() for n in sizes]
at = 6 + 16 * len(sizes)
out = struct.pack("<HHH", 0, 1, len(sizes))
for n, f in zip(sizes, files):
    out += struct.pack("<BBBBHHII", n % 256, n % 256, 0, 0, 1, 32, len(f), at)
    at += len(f)
open(sys.argv[2], "wb").write(out + b"".join(files))
PY

# The App Store refuses an icon with transparency, so there's no alpha channel.
rsvg-convert -w 1024 -h 1024 design/icon-apple.svg -o "$T/full.png"
convert "$T/full.png" -background white -alpha remove -alpha off -strip \
  PNG24:apple/Phone/Assets.xcassets/AppIcon.appiconset/icon.png

# On a Mac the shape is 824 of 1024 wide, with room around it for the shadow.
sed 's|<svg [^>]*>|<svg xmlns="http://www.w3.org/2000/svg" viewBox="-31.07 -31.07 318.14 318.14"><clipPath id="m"><path d="M58 0H198C238 0 256 18 256 58V198C256 238 238 256 198 256H58C18 256 0 238 0 198V58C0 18 18 0 58 0Z"/></clipPath><g clip-path="url(#m)">|; s|</svg>|</g></svg>|' \
  design/icon-apple.svg >"$T/mac.svg"
for n in 16 32 64 128 256 512 1024; do rsvg-convert -w $n -h $n "$T/mac.svg" -o "$T/m$n.png"; done
python3 - "$T" mac/Vault.icns <<'PY'
import struct, sys
kinds = {"icp4": 16, "icp5": 32, "ic11": 32, "ic12": 64, "ic07": 128, "ic13": 256, "ic08": 256,
         "ic14": 512, "ic09": 512, "ic10": 1024}
out = b""
for kind, n in kinds.items():
    f = open(f"{sys.argv[1]}/m{n}.png", "rb").read()
    out += kind.encode() + struct.pack(">I", len(f) + 8) + f
open(sys.argv[2], "wb").write(b"icns" + struct.pack(">I", len(out) + 8) + out)
PY
