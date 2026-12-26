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
mkdir "$tmp/peer"
cp ../nearby/{go.mod,*.go} Tests/Nearby/interop_test.go "$tmp/peer/"
(cd "$tmp/peer" && GOOS=darwin go test -c -o "$tmp/interop")
bash core.sh "$tmp/libtransfer.a"
swiftc "$tmp/libtransfer.a" -import-objc-header Sources/Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Sources/Recovery.swift Sources/Control.swift Sources/Cable.swift Sources/Hybrid.swift Sources/LinkTest.swift Sources/Wireless.swift Sources/Stream.swift Sources/Updates.swift Sources/NotchDrop.swift Sources/ShareBar.swift Sources/Engine.swift Sources/Nearby*.swift Sources/Model.swift Sources/Table.swift Sources/Appearance.swift Tests/Nearby/Interop.swift Tests/main.swift -o "$tmp/test"
NEARBY_CONFORMANCE_VECTORS="$PWD/../nearby/conformance/vectors.json" "$tmp/test" "$tmp/interop"
