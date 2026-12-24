#!/bin/sh
# Draws the app's icons from svg/ as 16, 32 and 64 pixel TIFFs. The theme
# tints anything named "-symbolic". Needs rsvg-convert and ImageMagick; the
# results are committed, so building the app doesn't.
set -e
cd "$(dirname "$0")"
t=$(mktemp -d); trap 'rm -r "$t"' EXIT
for s in svg/*.svg; do
  n=$(basename "$s" .svg)
  for z in 16 32 64; do rsvg-convert -w $z -h $z "$s" -o "$t/$z.png"; done
  convert "$t/16.png" "$t/32.png" "$t/64.png" -strip -compress zip "vault-$n-symbolic.tiff"
done
