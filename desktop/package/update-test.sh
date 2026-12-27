#!/bin/bash
# Make two AppImages, 0.0.1 and 0.0.2, with a key that is made up here and
# thrown away, and a feed in a folder that offers the second to the first.
#   update-test.sh STAGE FOLDER      Needs pwsh, and PACKAGER.
# An app with this key must never be given to anyone.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); stage=$(cd "$1" && pwd); out=$(mkdir -p "$2" && cd "$2" && pwd)
[[ -x $stage/app/Vault.app/gp-update-helper ]] || { echo "this app was built without PACKAGER" >&2; exit 1; }
seed=$(od -An -N32 -tx1 /dev/urandom | tr -d ' \n')
key=$("$here/sign-feed.py" --public <<<"$seed")
rm -rf "$here/dist/update-test"
for v in 0.0.1 0.0.2; do
  "$here/update-test.py" manifest "$here/package.manifest.json" "$here/update-test.$v.json" "$key" \
    "$(realpath --relative-to="$here" "$stage")" "$v"
  xvfb-run -a pwsh -NoProfile -File "$PACKAGER/scripts/run-packaging-pipeline.ps1" -Manifest "$here/update-test.$v.json" \
    -Backend appimage -SkipBuild -SkipStage -PackageVersion "$v" >"$out/$v.log" 2>&1 || { tail -30 "$out/$v.log" >&2; exit 1; }
  # Not some other folder's app.
  grep -q gp-update-helper < <(find "$here/dist/update-test/tmp" -name gp-update-helper) || { echo "packed another app" >&2; exit 1; }
  rm "$here/update-test.$v.json"
done
cp "$here"/dist/update-test/packages/*0.0.*.AppImage "$out"
feed=$(ls "$here"/dist/update-test/packages/*0.0.2*.update-feed.json)
"$here/update-test.py" feed "$feed" "$out/feed.json" "file://$out"
"$here/sign-feed.py" "$out/feed.json" "$out" <<<"$seed"
echo "$key" >"$out/key.txt"
ls -l "$out"
