#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
prefix=$(brew --prefix)
swiftc -import-objc-header Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Control.swift Cable.swift Hybrid.swift LinkTest.swift Wireless.swift Engine.swift Tests/Device/main.swift -o "$tmp/test"
"$tmp/test"
