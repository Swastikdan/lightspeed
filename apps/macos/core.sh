#!/bin/bash
set -eu
MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-$(sw_vers -productVersion | cut -d. -f1).0}" \
  rustc --edition=2021 --target "$(uname -m | sed 's/arm64/aarch64/')-apple-darwin" \
  --crate-type staticlib -C panic=abort -O ../core/transfer.rs -o "$1"
