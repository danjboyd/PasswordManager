#!/bin/bash
# Lay out the Windows app with everything it needs: GNUstep, Trellis and their
# libraries. Run it in the toolchain's own shell. Usage: stage.sh FOLDER
# TRELLIS and CROMATICA are built checkouts. The app must be built first, optimized.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
stage=$(mkdir -p "$1" && cd "$1" && pwd)
trellis=${TRELLIS:?} cromatica=${CROMATICA:?}
clang=/clang64
rm -rf "${stage:?}"/*
bin=$stage/runtime/bin system=$stage/runtime/System licenses=$stage/metadata/licenses
mkdir -p "$stage/app" "$bin" "$system/Tools" "$system/Library/Bundles" "$system/Library/Libraries" \
  "$stage/runtime/lib/GNUstep" "$stage/metadata/icons" "$licenses" "$stage/logs"

# The stand-in for Windows Hello says yes to anyone. It's for trying the screens.
if grep -rqaF "STAND-IN FOR WINDOWS HELLO" "$here/../../Vault.app"; then
  echo "stage.sh: this app was built with the stand-in for Windows Hello" >&2; exit 1
fi
cp -r "$here/../../Vault.app" "$stage/app/"
gs=$clang/lib/GNUstep
for d in libgnustep-back-032.bundle GSPrinting; do cp -r "$gs/Bundles/$d" "$system/Library/Bundles/"; done
for d in ColorPickers Fonts Images KeyBindings PostScript; do [[ ! -d $gs/$d ]] || cp -r "$gs/$d" "$system/Library/"; done
mkdir -p "$system/Library/Themes"; cp -r "$cromatica/theme/Cromatica.theme" "$system/Library/Themes/"
for d in gnustep-base gnustep-gui; do cp -r "$gs/Libraries/$d" "$system/Library/Libraries/"; done
cp $clang/bin/{gdnc,gpbs,make_services}.exe "$system/Tools/"
cp $clang/bin/defaults.exe "$bin/"
cp "$trellis"/obj/*Trellis*.dll "$bin/"
find "$stage" -name stamp.make -delete

# Every library that these need and the toolchain has. The rest is Windows' own.
# The packager checks that nothing is missing.
declare -A seen
queue=()
while read -r f; do queue+=("$f"); done < <(find "$stage" -name '*.dll' -o -name '*.exe')
while ((${#queue[@]})); do
  f=${queue[0]}; queue=("${queue[@]:1}")
  [[ -z ${seen[$f]:-} ]] || continue
  seen[$f]=1
  while read -r name; do
    [[ -f $clang/bin/$name && ! -e $bin/$name ]] || continue
    cp "$clang/bin/$name" "$bin/"; queue+=("$bin/$name")
  done < <(llvm-objdump -p "$f" | awk '/DLL Name:/ { print $3 }')
done
# The command starts by hand too, and then only looks beside itself.
cp "$clang/bin/libunwind.dll" "$stage/app/Vault.app/Resources/"
find "$stage" \( -name '*.dll' -o -name '*.exe' \) -exec llvm-strip --strip-debug {} +

# base reads this from beside its own library.
cat >"$bin/GNUstep.conf" <<'END'
GNUSTEP_USER_CONFIG_FILE=
GNUSTEP_SYSTEM_ROOT=../System
GNUSTEP_LOCAL_ROOT=../System
GNUSTEP_NETWORK_ROOT=../System
GNUSTEP_SYSTEM_LIBRARY=../System/Library
GNUSTEP_SYSTEM_TOOLS=../System/Tools
GNUSTEP_NETWORK_LIBRARY=../System/Library
GNUSTEP_NETWORK_TOOLS=../System/Tools
GNUSTEP_LOCAL_LIBRARY=../lib/GNUstep
GNUSTEP_LOCAL_TOOLS=../System/Tools
END

cp "$here/../../../LICENSE" "$licenses/Vault.txt"
# The program that puts a new version in place, if this app has it.
if [[ -e $stage/app/Vault.app/gp-update-helper.exe ]]; then
  cp "$PACKAGER/LICENSE" "$licenses/gnustep-packager.txt"
  cp "$PACKAGER/updater/objc/gp-update-helper/Source/monocypher/LICENCE.md" "$licenses/Monocypher.txt"
fi
cp "$trellis/COPYING.LIB" "$licenses/LGPL-2.1.txt"
cp "$cromatica/NOTICE" "$licenses/Cromatica.txt"
cp "$cromatica/theme/Resources/Fonts/OFL.txt" "$licenses/CromaticaSans-OFL.txt"
cp -r $clang/share/licenses "$licenses/libraries"
# The toolchain has these libraries without their texts.
cp "$here"/../licenses/{GPL-2,GPL-3,LGPL-3,libobjc2,libdispatch,p11-kit,giflib,libxslt}.txt "$licenses/"
python3 "$here/../rust-licenses.py" x86_64-pc-windows-gnullvm "$licenses/Rust.txt"
cat >"$licenses/GnuTLS.txt" <<'END'
GnuTLS, Copyright the Free Software Foundation, Inc. and others:
LGPL-2.1-or-later, see LGPL-2.1.txt.
Nettle and hogweed, Copyright Niels Moller and others, GMP, Copyright the Free
Software Foundation, Inc., and libidn2, Copyright Simon Josefsson and others:
LGPL-3.0-or-later or GPL-2.0-or-later, see LGPL-3.txt, GPL-3.txt and GPL-2.txt.
Vault uses them under the LGPL.
END
cat >"$licenses/GNUstep.txt" <<'END'
GNUstep's base, gui and back libraries, Copyright the Free Software Foundation,
Inc., Trellis and the Cromatica theme: LGPL-2.1-or-later, see LGPL-2.1.txt.
Cromatica has changes for Windows: .github/cromatica-windows.patch in our source.
The tools gdnc, gpbs, make_services and defaults: GPL-3.0-or-later, see
GPL-3.txt.
libobjc2, Copyright David Chisnall and contributors: MIT, see libobjc2.txt.
libdispatch, Copyright Apple Inc. and the Swift project authors: Apache-2.0
with the Swift runtime library exception, see libdispatch.txt.
The other libraries: see the folder "libraries".

These are separate files, so you can put your own build in their place.
Source: https://github.com/danjboyd/PasswordManager says where each is from.
END
cp "$here/vault.ico" "$stage/metadata/icons/"
echo "Laid out $(du -sh "$stage" | cut -f1)"
