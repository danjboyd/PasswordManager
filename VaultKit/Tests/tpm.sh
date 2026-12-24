#!/bin/sh
# The PIN's part of the tests, against a software TPM (needs swtpm and a core
# built with --features vault-ffi/tpm).
#   VaultKit/Tests/tpm.sh PATH-OF-VAULT-COMMAND [PROGRAM...]
set -e
here=$(cd "$(dirname "$0")" && pwd)
vault=$1; shift
dir=$(mktemp -d)
port=${VAULT_TPM_PORT:-24730}
swtpm socket --tpm2 --flags not-need-init,startup-clear --tpmstate "dir=$dir" \
  --server "type=tcp,port=$port" --ctrl "type=tcp,port=$((port + 1))" &
tpm=$!
trap 'kill $tpm 2>/dev/null; rm -rf "$dir"' EXIT
sleep 1
export VAULT_TPM="swtpm:host=127.0.0.1,port=$port" VAULT_TPM_BOOT=1
if [ $# -gt 0 ]; then "$@"; else "$here/../obj/vaultkit-test" "$vault"; fi
