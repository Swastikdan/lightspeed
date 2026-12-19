#!/bin/bash
# Compatibility entry point for local builds and CI release packaging.
set -eu
cd "$(dirname "$0")/.."
export LIGHTSPEED_VERSION="${LIGHTSPEED_VERSION:-${GALILEO_VERSION:-$(tr -d '[:space:]' < VERSION)}}"
export LIGHTSPEED_BUILD="${LIGHTSPEED_BUILD:-${GALILEO_BUILD:-2}}"

package_assets() {
  local app=apps/macos/dist/Lightspeed.app apk=apps/android/dist/Lightspeed.apk
  codesign --verify --deep --strict "$app"
  cmp "$apk" "$app/Contents/Resources/Lightspeed.apk"
  mkdir -p dist
  ditto -c -k --keepParent "$app" dist/Lightspeed-macOS.zip
  cp "$apk" dist/Lightspeed.apk
  (cd dist && shasum -a 256 Lightspeed-macOS.zip Lightspeed.apk > SHA256SUMS.txt)
  cat dist/SHA256SUMS.txt
}

case "${1:-all}" in
  android) pnpm run build:android ;;
  mac|macos) pnpm run build:macos ;;
  site|web) pnpm run build:web ;;
  test) pnpm test ;;
  all) pnpm run build ;;
  package) package_assets ;;
  release) pnpm run check && pnpm run build && pnpm test && package_assets ;;
  -h|--help|help) echo "Usage: createkit/build.sh [all|android|mac|site|test|package|release]" ;;
  *) echo "Unknown target: $1" >&2; exit 1 ;;
esac
