#!/bin/bash
# What a build has to pass before anyone gets it, side by side, in some 5 minutes:
# the core, VaultKit, each window's drawing, every way by keyboard with a server,
# and that no secret stays in memory after locking. The rest can run while the
# build is in use. Build first, as the README says; needs TRELLIS, THEME, WM,
# VAULT and SMALL_SERVER, like the tests it starts.
set -u
here=$(cd "$(dirname "$0")" && pwd); root=$here/../..
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
names=() ids=()
t() {
  local n=$1; shift
  "$@" >"$out/$n" 2>&1 & names+=("$n") ids+=($!)
}
cd "$root" || exit 1
make -C VaultKit check >"$out/VaultKit" 2>&1; kit=$?
t core cargo test --locked --workspace --no-fail-fast -- --skip any_step
t memory "$here/alone/alone.sh"
t drawing "$here/drawn.sh"
t keyboard python3 "$here/keys/keys.py"
bad=0
[ $kit = 0 ] && echo "ok    VaultKit" || { bad=1; echo "FAIL  VaultKit"; tail -30 "$out/VaultKit"; }
for i in "${!ids[@]}"; do
  if wait "${ids[i]}"; then echo "ok    ${names[i]}"; else bad=1; echo "FAIL  ${names[i]}"; grep -E 'FAIL|panicked|^error' -A3 "$out/${names[i]}" | tail -30; fi
done
exit $bad
