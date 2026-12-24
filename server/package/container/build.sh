#!/bin/sh
# Make the container image `vaultserver`: build.sh PACKAGE.deb. It uses docker, or
# podman if that's what there is.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
engine=$(command -v docker || command -v podman)
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
cp "$1" "$work/vaultserver.deb"
cp "$here/Dockerfile" "$here/vaultserver-container" "$work/"
chmod 755 "$work/vaultserver-container"
"$engine" build -q -t vaultserver "$work"
