#!/bin/sh
# Fuzz one target: fuzz/run.sh TARGET SECONDS [JOBS]
# TARGET is formats, files, server, hostile, send or codes. It needs cargo-fuzz and clang.
# Finds are kept in fuzz/artifacts.
set -eu
cd "$(dirname "$0")/.."
# The sanitizers come with the ordinary compiler, but need its say-so.
export RUSTC_BOOTSTRAP=1
mkdir -p "fuzz/corpus/$1"
exec cargo fuzz run "$1" -- -max_total_time="$2" -fork="${3:-1}" -max_len=65536 -rss_limit_mb=3000 -timeout=20
