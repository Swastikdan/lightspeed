#!/bin/bash
# CreateKit build pipeline for Galileo (Android APK, macOS app, landing page, release artifacts).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TARGET="${1:-all}"
VERSION="${GALILEO_VERSION:-0.0.1}"
BUILD_NUM="${GALILEO_BUILD:-1}"
OUT="$ROOT/dist"

usage() {
  cat <<USAGE
CreateKit — Galileo build tool

Usage: createkit/build.sh [all|android|mac|site|test|release]

Targets:
  android   Build & sign android/Galileo.apk
  mac       Build & ad-hoc sign Galileo.app (bundles android/Galileo.apk)
  site      Build Cloudflare static assets into site/dist
  test      Run local unit tests and TLS companion fixture tests
  release   Build everything and package dist/Galileo-macOS.zip, dist/Galileo.apk, and SHA256SUMS.txt
  all       Run android, mac, and site (default)

Environment overrides:
  GALILEO_VERSION        App version string (default: 0.0.1)
  GALILEO_BUILD          Build / versionCode number (default: 1)
  GALILEO_KEYSTORE       Android signing keystore (default: ~/.android/ferry-local.p12)
  ANDROID_HOME           Android SDK path
  JAVA_HOME              JDK 17 path
USAGE
}

build_android() {
  echo "==> [CreateKit] Building Android companion APK"
  GALILEO_VERSION="$VERSION" GALILEO_BUILD="$BUILD_NUM" bash "$ROOT/android/build.sh"
  ls -lh "$ROOT/android/Galileo.apk"
}

build_mac() {
  if [ ! -f "$ROOT/android/Galileo.apk" ]; then
    build_android
  fi
  echo "==> [CreateKit] Building macOS Galileo.app (v$VERSION)"
  GALILEO_VERSION="$VERSION" GALILEO_BUILD="$BUILD_NUM" bash "$ROOT/build.sh"
  codesign --verify --deep --strict "$ROOT/Galileo.app"
  ls -ld "$ROOT/Galileo.app"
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
  ditto -c -k --keepParent "$ROOT/Galileo.app" "$OUT/Galileo-macOS.zip"
  cp "$ROOT/android/Galileo.apk" "$OUT/Galileo.apk"
  (
    cd "$OUT"
    shasum -a 256 Galileo-macOS.zip Galileo.apk > SHA256SUMS.txt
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
