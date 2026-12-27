#!/bin/sh
# Build what the installers need: the core, the command and the app, optimized.
# Source GNUstep.sh first. TRELLIS and CROMATICA are built checkouts. With
# PACKAGER, a checkout of gnustep-packager, the app can update itself.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
# Debug information holds this folder's path, also after it's stripped. Without
# it, the same commit gives the same files anywhere (reproduce.sh).
export CARGO_PROFILE_RELEASE_DEBUG=0
(cd "$here/.." && cargo build --locked --release -p vault-ffi -p vault --features vault-ffi/tpm)
# Not the debug build's leftovers. make doesn't see that the core changed.
rm -rf "$here/Vault.app" "$here/obj"
make -C "$here" TARGET=../target/release TRELLIS="${TRELLIS:-$HOME/git/gnustep-trellis}" PACKAGER="${PACKAGER:-}"
