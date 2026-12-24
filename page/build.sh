#!/bin/sh
# Build web/page.wasm. Needs: rustup target add wasm32-unknown-unknown
set -eu
cd "$(dirname "$0")"
RUSTFLAGS='--cfg getrandom_backend="custom"' cargo build --locked --release --lib \
  --target wasm32-unknown-unknown
cp target/wasm32-unknown-unknown/release/vault_page.wasm web/page.wasm
