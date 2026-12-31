#!/bin/sh
# What goes on the disk image: stage.sh FOLDER. Build the app first.
set -eu
cd "$(dirname "$0")"
rm -rf dist/stage
[ "$1" = dist/stage ] || { echo "only dist/stage" >&2; exit 1; }
mkdir -p "$1/app" "$1/runtime" "$1/metadata/licenses"
ditto ../build/Vault.app "$1/app/Vault.app"
cp ../../LICENSE "$1/metadata/licenses/Vault.txt"
cp ../../apple/Fonts/OFL.txt "$1/metadata/licenses/CromaticaSans-OFL.txt"
python3 ../../desktop/package/rust-licenses.py aarch64-apple-darwin "$PWD/$1/metadata/licenses/Rust.txt"
