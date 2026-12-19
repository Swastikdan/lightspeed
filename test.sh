#!/bin/bash
set -eu
cd "$(dirname "$0")"
if [ -z "${SDKROOT:-}" ] || [ ! -d "${SDKROOT}" ]; then
  if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
    export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  fi
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
prefix=$(brew --prefix)
swiftc -import-objc-header Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Control.swift Cable.swift Hybrid.swift LinkTest.swift Wireless.swift Stream.swift Updates.swift NotchDrop.swift ShareBar.swift Engine.swift Model.swift Table.swift Tests/main.swift -o "$tmp/test"
"$tmp/test"
