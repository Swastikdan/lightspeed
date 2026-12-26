#!/bin/bash
set -eu
target="$(uname -m | sed 's/arm64/aarch64/')-apple-darwin"
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-$(sw_vers -productVersion | cut -d. -f1).0}"
cargo build --locked --release --manifest-path ../core/Cargo.toml --target "$target" --target-dir ../core/target
cp "../core/target/$target/release/libtransfer.a" "$1"
