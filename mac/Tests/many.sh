#!/bin/bash
# many.sh TEST-PROGRAM VAULT-COMMAND: see many.m. It makes the vault first.
set -eu
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export VAULT_FILE=$T/v.db VAULT_TOOL=$2
python3 -c "
print('title,username,password,url,notes')
for i in range(5000): print(f'Place {i:04d},user{i}@mail.example,invented-{i:04d},https://place{i:04d}.example,A note about number {i}')" >"$T/in.csv"
printf 'invented passphrase\ninvented passphrase\n' | "$2" start >/dev/null 2>&1
printf 'invented passphrase\n' | "$2" import "$T/in.csv" >/dev/null 2>&1
"$1" app "$T/key"
"$1" fill "$T/key"
