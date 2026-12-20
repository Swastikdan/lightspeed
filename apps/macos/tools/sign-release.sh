#!/bin/bash
# Re-sign only the verified staged bundle. Never fall back to ad hoc on release.
set -euo pipefail
umask 077
app=${1:?expected path to Lightspeed.app}
version=${2:?expected release version}
identity=C07F8B774DD1D4A5AFFF988961341AE9F516A5D7
requirement="identifier \"local.lightspeed.app\" and certificate leaf = H\"$identity\""
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.lightspeed.app
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$version"
codesign --verify --strict --deep "$app"

tmp=$(mktemp -d)
kc="$tmp/signing.keychain-db"
cleanup() {
  security delete-keychain "$kc" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
pw=$(openssl rand -hex 32)
security create-keychain -p "$pw" "$kc"
security unlock-keychain -p "$pw" "$kc"
printf '%s' "${LIGHTSPEED_MAC_P12:?missing release certificate}" | base64 -D > "$tmp/identity.p12"
security import "$tmp/identity.p12" -k "$kc" -P "${LIGHTSPEED_MAC_P12_PASSWORD:?missing certificate password}" -T /usr/bin/codesign
unset LIGHTSPEED_MAC_P12 LIGHTSPEED_MAC_P12_PASSWORD
security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$kc" >/dev/null

sign=(codesign --force --keychain "$kc" --timestamp=none --sign "$identity")
for lib in libmtp.9 libusb-1.0.0; do
  "${sign[@]}" "$app/Contents/Frameworks/$lib.dylib"
done
"${sign[@]}" --preserve-metadata=entitlements "$app/Contents/PlugIns/LightspeedShare.appex"
"${sign[@]}" "$app"
codesign --verify --deep --strict -R="$requirement" "$app"
# The embedded rule must match future builds, not just today's executable hash.
actual=$(codesign -dr - "$app" 2>&1 | sed -n 's/^designated => //p')
[[ "$(echo "$actual" | tr a-f A-F)" == "$(echo "$requirement" | tr a-f A-F)" ]]
