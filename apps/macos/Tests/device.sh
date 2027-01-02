#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
prefix=$(brew --prefix)
bash core.sh "$tmp/libtransfer.a"
swiftc "$tmp/libtransfer.a" -import-objc-header Sources/Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Sources/Recovery.swift Sources/Control.swift Sources/Cable.swift Sources/Hybrid.swift Sources/LinkTest.swift Sources/Wireless.swift Sources/Listing.swift Sources/Engine.swift Tests/Device/main.swift -o "$tmp/test"
"$tmp/test"
