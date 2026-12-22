#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
if [ -z "${SDKROOT:-}" ] || [ ! -d "${SDKROOT}" ]; then
  if [ -d "/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk" ]; then
    export SDKROOT="/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk"
  fi
fi
tmp=$(mktemp -d)
trap 'if [ -n "${pid:-}" ]; then kill "$pid" 2>/dev/null || true; fi; rm -rf "$tmp"' EXIT
mkdir "$tmp/shared"
fixture=${LIGHTSPEED_FIXTURE_JAR:-$tmp}
if [ -z "${LIGHTSPEED_FIXTURE_JAR:-}" ]; then
  javac -d "$tmp" ../android/src/local/lightspeed/Server.java ../android/tests/Fixture.java
fi
keytool -genkeypair -alias test -keyalg EC -groupname secp256r1 -storepass fixture -keystore "$tmp/key.p12" -dname CN=fixture >/dev/null 2>&1
java -cp "$fixture" local.lightspeed.Fixture "$tmp/key.p12" "$tmp/shared" > "$tmp/pin" &
pid=$!
prefix=$(brew --prefix)
bash core.sh "$tmp/libtransfer.a"
swiftc "$tmp/libtransfer.a" -import-objc-header Sources/Bridge.h -I "$prefix/include" -L "$prefix/lib" -lmtp -lusb-1.0 Sources/Recovery.swift Sources/Control.swift Sources/Cable.swift Sources/Hybrid.swift Sources/LinkTest.swift Sources/Wireless.swift Sources/Stream.swift Sources/Engine.swift Sources/Updates.swift Sources/NotchDrop.swift Sources/ShareBar.swift Sources/Nearby*.swift Sources/Model.swift Sources/Table.swift Tests/Wireless/main.swift -o "$tmp/test"
"$tmp/test" "$(head -n 1 "$tmp/pin")" "$tmp/shared" "$(sed -n 2p "$tmp/pin")"
grep -qx "BOTH 22020747" "$tmp/pin"
grep -q "^COMPLETED received " "$tmp/pin"
grep -q "^COMPLETED sent " "$tmp/pin"
test "$(grep -cx APPROVAL "$tmp/pin")" -eq 2 || { echo "Expected only the denied and accepted first-use prompts"; exit 1; }
echo "PASS companion received both-link totals and history completion events"
