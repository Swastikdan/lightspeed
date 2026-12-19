#!/bin/bash
# CreateKit build pipeline for Lightspeed (Android APK, macOS app, landing page, release artifacts).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TARGET="${1:-all}"
DEFAULT_VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION" 2>/dev/null || echo 0.0.2)"
VERSION="${LIGHTSPEED_VERSION:-${GALILEO_VERSION:-$DEFAULT_VERSION}}"
BUILD_NUM="${LIGHTSPEED_BUILD:-${GALILEO_BUILD:-2}}"
OUT="$ROOT/dist"

usage() {
  cat <<USAGE
CreateKit — Lightspeed build tool

Usage: createkit/build.sh [all|android|mac|site|test|release]

Targets:
  android   Build & sign android/Lightspeed.apk
  mac       Build & ad-hoc sign Lightspeed.app (bundles android/Lightspeed.apk)
  site      Build Cloudflare static assets into site/dist
  test      Run local unit tests and TLS companion fixture tests
  release   Build everything and package dist/Lightspeed-macOS.zip, dist/Lightspeed.apk, and SHA256SUMS.txt
  all       Run android, mac, and site (default)

Environment overrides:
  LIGHTSPEED_VERSION     App version string (default: 0.0.1)
  LIGHTSPEED_BUILD       Build / versionCode number (default: 1)
  LIGHTSPEED_KEYSTORE    Android signing keystore (default: ~/.android/ferry-local.p12)
  ANDROID_HOME           Android SDK path
  JAVA_HOME              JDK 17 path
USAGE
}

build_android() {
  echo "==> [CreateKit] Building Android companion APK"
  LIGHTSPEED_VERSION="$VERSION" LIGHTSPEED_BUILD="$BUILD_NUM" bash "$ROOT/android/build.sh"
  ls -lh "$ROOT/android/Lightspeed.apk"
}

build_mac() {
  if [ ! -f "$ROOT/android/Lightspeed.apk" ]; then
    build_android
  fi
  echo "==> [CreateKit] Building macOS Lightspeed.app (v$VERSION)"
  LIGHTSPEED_VERSION="$VERSION" LIGHTSPEED_BUILD="$BUILD_NUM" bash "$ROOT/build.sh"
  codesign --verify --deep --strict "$ROOT/Lightspeed.app"
  ls -ld "$ROOT/Lightspeed.app"
}

build_site() {
  echo "==> [CreateKit] Building Cloudflare landing page (site/dist)"
  node "$ROOT/site/build.mjs"
  ls -lh "$ROOT/site/dist"
}

run_tests() {
  echo "==> [CreateKit] Running Mac unit tests"
  bash "$ROOT/test.sh"
  echo "==> [CreateKit] Running TLS companion server tests"
  bash "$ROOT/Tests/wireless.sh"
}

package_release() {
  build_android
  build_mac
  build_site
  echo "==> [CreateKit] Packaging release assets into dist/"
  rm -rf "$OUT"
  mkdir -p "$OUT"
  ditto -c -k --keepParent "$ROOT/Lightspeed.app" "$OUT/Lightspeed-macOS.zip"
  cp "$ROOT/android/Lightspeed.apk" "$OUT/Lightspeed.apk"
  (
    cd "$OUT"
    shasum -a 256 Lightspeed-macOS.zip Lightspeed.apk > SHA256SUMS.txt
  )
  ls -lh "$OUT"
  cat "$OUT/SHA256SUMS.txt"
}

case "$TARGET" in
  android) build_android ;;
  mac) build_mac ;;
  site) build_site ;;
  test) run_tests ;;
  release) package_release ;;
  all) build_android; build_mac; build_site ;;
  -h|--help|help) usage ;;
  *) echo "Unknown target: $TARGET" >&2; usage >&2; exit 1 ;;
esac
