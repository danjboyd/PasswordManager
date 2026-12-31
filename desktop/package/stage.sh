#!/bin/bash
# Lay out the app with everything it needs that a desktop may not have: the
# patched GNUstep, the Cromatica theme, Trellis and their libraries. Both
# installers are made from this folder. Usage: stage.sh FOLDER
# Needs patchelf, and TRELLIS and CROMATICA like build.sh.
set -euo pipefail
umask 022
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mkdir -p "$1" && cd "$1" && pwd)
trellis=${TRELLIS:-$HOME/git/gnustep-trellis}
theme=${CROMATICA:-$HOME/git/cromatica-theme}/theme/Cromatica.theme
: "${GNUSTEP_MAKEFILES:?source GNUstep.sh first}"
gs=$(gnustep-config --variable=GNUSTEP_LOCAL_LIBRARY)
tools=$(gnustep-config --variable=GNUSTEP_LOCAL_TOOLS)
export LD_LIBRARY_PATH=$trellis/obj:${LD_LIBRARY_PATH:-}

rm -rf "${stage:?}"/*
lib=$stage/runtime/lib system=$stage/runtime/System licenses=$stage/metadata/licenses
mkdir -p "$stage/app" "$lib" "$system/Library/Libraries" "$system/Library/Themes" \
  "$system/Library/Bundles" "$system/Tools" "$stage/metadata/icons" "$licenses" "$stage/logs"

# The stand-in for Windows Hello says yes to anyone. It's for trying the screens.
if grep -rqaF "STAND-IN FOR WINDOWS HELLO" "$here/../Vault.app"; then
  echo "stage.sh: this app was built with the stand-in for Windows Hello" >&2; exit 1
fi
cp -rL "$here/../Vault.app" "$stage/app/"
cp -rL "$theme" "$system/Library/Themes/"
for d in libgnustep-back-032.bundle GSPrinting; do cp -rL "$gs/Bundles/$d" "$system/Library/Bundles/"; done
for d in ColorPickers Images KeyBindings PostScript; do cp -rL "$gs/$d" "$system/Library/"; done
for d in gnustep-base gnustep-gui; do cp -rL "$gs/Libraries/$d" "$system/Library/Libraries/"; done
cp -L "$tools"/{gdnc,gpbs,make_services,defaults} "$system/Tools/"
find "$stage" -name stamp.make -delete
find "$stage" -name Headers -prune -exec rm -r {} +

elves() { find "$stage" -type f -exec sh -c 'head -c4 "$1" | grep -q ELF' _ {} \; -print; }

# What every desktop has, and what must match its drivers, stays theirs.
theirs='^(linux-vdso|ld-linux.*|lib(c|m|dl|rt|pthread|gcc_s|stdc\+\+|X11|xcb|Xau|Xdmcp|ICE|SM|uuid|fontconfig|freetype|expat|z|resolv))\.so'
declare -A from
while read -r name path; do
  [[ $name =~ $theirs ]] && continue
  [[ -e $path ]] || { echo "stage.sh: $name isn't on this computer" >&2; exit 1; }
  from[$name]=$path
done < <(elves | xargs ldd 2>/dev/null | awk '$2 == "=>" { print $1, $3 }' | sort -u)
# The TPM's library loads this one by itself.
from[libtss2-tcti-device.so.0]=$(dirname "${from[libtss2-tctildr.so.0]}")/libtss2-tcti-device.so.0
for name in "${!from[@]}"; do cp -L "${from[$name]}" "$lib/$name"; done

# Each file finds the libraries by itself. A search path in the environment
# would reach the browser and other programs that the app starts.
while read -r f; do
  strip --strip-debug "$f"
  [[ $f == */Resources/vault ]] && continue
  patchelf --set-rpath "\$ORIGIN/$(realpath --relative-to="$(dirname "$f")" "$lib")" "$f"
done < <(elves)

# ---- Licenses ----
cp "$here/../../LICENSE" "$licenses/Vault.txt"
cp "$trellis/COPYING.LIB" "$licenses/LGPL-2.1.txt"
cp "$here"/licenses/{GPL-3,libobjc2,libdispatch}.txt "$licenses/"
python3 "$here/rust-licenses.py" x86_64-unknown-linux-gnu "$licenses/Rust.txt" --features vault-ffi/tpm
cp "$theme/../../NOTICE" "$licenses/Cromatica.txt"
cp "$theme/Resources/Fonts/OFL.txt" "$licenses/CromaticaSans-OFL.txt"
cp "$theme/Resources/Fonts/FONTLOG.txt" "$licenses/CromaticaSans-FONTLOG.txt"
for f in "$system"/Library/Themes/Cromatica.theme/Resources/Fonts/{OFL,FONTLOG}.txt; do
  [[ -s $f ]] || { echo "stage.sh: the font's $(basename "$f") must go along" >&2; exit 1; }
done
cat >"$licenses/GNUstep.txt" <<'END'
GNUstep's base, gui and back libraries and its tools, Copyright the Free
Software Foundation, Inc., and Trellis: LGPL-2.1-or-later, see LGPL-2.1.txt.
Cromatica has changes of ours: .github/cromatica-windows.patch in our source.
The tools gdnc, gpbs, make_services and defaults: GPL-3.0-or-later, see
GPL-3.txt.
libobjc2, Copyright David Chisnall and contributors: MIT, see libobjc2.txt.
libdispatch and libBlocksRuntime, Copyright Apple Inc. and the Swift project
authors: Apache-2.0 with the Swift runtime library exception, see
libdispatch.txt.

These are separate files, so you can put your own build in their place.
Source: https://github.com/danjboyd/PasswordManager says where each is from.
END
# The program that puts a new version in place, if this app has it.
if [[ -e $stage/app/Vault.app/gp-update-helper ]]; then
  cp "$PACKAGER/LICENSE" "$licenses/gnustep-packager.txt"
  cp "$PACKAGER/updater/objc/gp-update-helper/Source/monocypher/LICENCE.md" "$licenses/Monocypher.txt"
fi
for name in "${!from[@]}"; do
  pkg=$(dpkg -S "$(realpath "${from[$name]}")" 2>/dev/null | cut -d: -f1 | head -1) || true
  [[ -z $pkg ]] || cp -L "/usr/share/doc/$pkg/copyright" "$licenses/debian-$pkg.txt"
done
rsvg-convert -w 256 -h 256 "$here/vault.svg" -o "$stage/metadata/icons/vault.png"
echo "Laid out $(du -sh "$stage" | cut -f1) in $stage"
