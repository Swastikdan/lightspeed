#!/bin/bash
# Re-sign only the verified staged bundle. Never fall back to ad hoc on release.
set -euo pipefail
umask 077
# Report the failing line without tracing commands that contain secrets.
trap 'echo "::error file=apps/macos/tools/sign-release.sh,line=$LINENO::macOS release signing failed at line $LINENO" >&2' ERR
app=${1:?expected path to Lightspeed.app}
version=${2:?expected release version}
identity=C07F8B774DD1D4A5AFFF988961341AE9F516A5D7
requirement="identifier \"local.lightspeed.app\" and certificate leaf = H\"$identity\""
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = local.lightspeed.app
bundle_version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")
if [[ "$bundle_version" != "$version" ]]; then
  echo "::error::Expected Lightspeed $version, found $bundle_version" >&2
  exit 1
fi
codesign --verify --strict --deep "$app"

tmp=$(mktemp -d)
kc="$tmp/signing.keychain-db"
original_keychains=()
while IFS= read -r path; do
  [[ -z "$path" ]] || original_keychains+=("$path")
done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"$//')
restore_search_list=false
cleanup() {
  if $restore_search_list; then
    security list-keychains -d user -s "${original_keychains[@]}" || echo "::warning::Could not restore keychain search list" >&2
  fi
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
# Include self-signed identities, which find-identity -v would filter out.
fingerprints=$(security find-identity -p codesigning "$kc" | awk 'length($2) == 40 && $2 ~ /^[[:xdigit:]]+$/ {print toupper($2)}' | sort -u)
if ! grep -Fxq "$identity" <<< "$fingerprints"; then
  echo "::error::Expected signing identity $identity. Imported code-signing fingerprints: ${fingerprints:-none}. Check LIGHTSPEED_MAC_P12 in mac-signing." >&2
  exit 1
fi
security set-key-partition-list -S apple-tool:,apple: -s -k "$pw" "$kc" >/dev/null

# Make the temporary keychain discoverable to macOS signing services as well as codesign.
if (( ${#original_keychains[@]} )); then
  restore_search_list=true
  security list-keychains -d user -s "$kc" "${original_keychains[@]}"
fi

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
