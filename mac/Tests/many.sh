#!/bin/bash
# many.sh TEST-PROGRAM VAULT-COMMAND: see many.m. It makes the vault first.
set -eu
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export VAULT_FILE=$T/v.db VAULT_TOOL=$2
python3 -c "
import base64
print('title,username,password,url,notes,totp')
# One in five has a one-time code.
for i in range(5000): print(f'Place {i:04d},user{i}@mail.example,invented-{i:04d},https://place{i:04d}.example,A note about number {i},' + (base64.b32encode(b'invented %011d' % i).decode() if i % 5 == 0 else ''))" >"$T/in.csv"
printf 'invented passphrase\ninvented passphrase\n' | "$2" start >/dev/null 2>&1
printf 'invented passphrase\n' | "$2" import "$T/in.csv" >/dev/null 2>&1
"$1" app "$T/key"
# Filling is a new process every time, and the first windows of one take as long as
# the machine likes. So it has three tries, and two must be under a second.
slow=0
for _ in 1 2 3; do
  "$1" fill "$T/key" && continue || r=$?
  [[ $r == 3 ]] || exit 1
  slow=$((slow + 1))
done
[[ $slow -lt 2 ]] || { echo "FAIL  filling took a second or more in $slow of 3 tries"; exit 1; }
