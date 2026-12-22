#!/bin/bash
# Compatibility entry point for local builds and CI release packaging.
set -eu
cd "$(dirname "$0")/.."
export LIGHTSPEED_VERSION="${LIGHTSPEED_VERSION:-$(tr -d '[:space:]' < VERSION)}"
export LIGHTSPEED_BUILD="${LIGHTSPEED_BUILD:-2}"

package_assets() {
  local app=apps/macos/dist/Lightspeed.app
  codesign --verify --deep --strict "$app"
  test ! -e "$app/Contents/Resources/Lightspeed.apk"
  mkdir -p dist
  ditto -c -k --keepParent "$app" dist/Lightspeed-macOS.zip
  if [ -n "${MACOS_CODESIGN_IDENTITY:-}" ] && [ "${MACOS_CODESIGN_IDENTITY}" != "-" ]; then
    if [ -n "${MACOS_NOTARY_KEYCHAIN_PROFILE:-}" ]; then
      xcrun notarytool submit dist/Lightspeed-macOS.zip --keychain-profile "$MACOS_NOTARY_KEYCHAIN_PROFILE" --wait
      xcrun stapler staple "$app"
      ditto -c -k --keepParent "$app" dist/Lightspeed-macOS.zip
    elif [ -n "${MACOS_NOTARY_KEY_PATH:-}" ] && [ -n "${MACOS_NOTARY_KEY_ID:-}" ] && [ -n "${MACOS_NOTARY_ISSUER_ID:-}" ]; then
      xcrun notarytool submit dist/Lightspeed-macOS.zip \
        --key "$MACOS_NOTARY_KEY_PATH" \
        --key-id "$MACOS_NOTARY_KEY_ID" \
        --issuer "$MACOS_NOTARY_ISSUER_ID" \
        --wait
      xcrun stapler staple "$app"
      ditto -c -k --keepParent "$app" dist/Lightspeed-macOS.zip
    fi
  fi
  # Only the final signer creates the release DMG.
  local files=(Lightspeed-macOS.zip)
  if [ "${1:-}" != stage ]; then
    bash apps/macos/tools/dmg.sh
    files+=(Lightspeed-macOS.dmg)
  fi
  if [ "${1:-}" = all ]; then
    cp apps/android/dist/Lightspeed.apk dist/
    files+=(Lightspeed.apk)
  fi
  (cd dist && shasum -a 256 "${files[@]}" > SHA256SUMS.txt)
  cat dist/SHA256SUMS.txt
}

case "${1:-all}" in
  android) pnpm run build:android ;;
  mac|macos) pnpm run build:macos ;;
  site|web) pnpm run build:web ;;
  test) pnpm test ;;
  all) pnpm run build ;;
  stage|package) package_assets "$1" ;;
  release) pnpm run check && pnpm run build && pnpm test && package_assets all ;;
  -h|--help|help) echo "Usage: createkit/build.sh [all|android|mac|site|test|stage|package|release]" ;;
  *) echo "Unknown target: $1" >&2; exit 1 ;;
esac
