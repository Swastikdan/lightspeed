#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
prefix=$(brew --prefix)
swiftc -import-objc-header Sources/Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Sources/Control.swift Sources/Cable.swift Sources/Hybrid.swift Sources/LinkTest.swift Sources/Wireless.swift Sources/Engine.swift Tests/Device/main.swift -o "$tmp/test"
"$tmp/test"
