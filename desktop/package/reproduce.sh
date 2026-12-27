#!/bin/bash
# Build this commit twice, in two folders with different names, and compare the
# Debian packages byte for byte. The compilers, GNUstep, Trellis and Cromatica
# must be the same ones. Usage: reproduce.sh, with TRELLIS and CROMATICA like
# build.sh. Takes about three minutes.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=$(mktemp -d "${TMPDIR:-/var/tmp}/vault-twice.XXXXXX")
one=$work/one two=$work/a-longer-name
done_with() {
  for d in "$one" "$two"; do git -C "$here" worktree remove --force "$d" 2>/dev/null || true; done
  rm -r "${work:?}"
}
trap done_with EXIT
make_in() {
  git -C "$here" worktree add -q --detach "$1" HEAD
  "$1/desktop/package/build.sh" && "$1/desktop/package/stage.sh" "$1.stage" &&
    "$1/desktop/package/debian.sh" "$1.stage" "$1.out"
}
make_in "$one" >"$work/one.log" 2>&1 & a=$!
make_in "$two" >"$work/two.log" 2>&1 & b=$!
wait $a || { tail -20 "$work/one.log" >&2; exit 1; }
wait $b || { tail -20 "$work/two.log" >&2; exit 1; }
sums() { (cd "$1" && find . -type f -print0 | sort -z | xargs -0 sha256sum); }
diff <(sums "$one.stage") <(sums "$two.stage") >&2 || { echo "reproduce.sh: these files differ" >&2; exit 1; }
cmp "$one.out"/*.deb "$two.out"/*.deb || { echo "reproduce.sh: the files are the same, their package isn't" >&2; exit 1; }
sha256sum "$one.out"/*.deb | sed "s#$one.out/##"
echo "both builds are the same"
