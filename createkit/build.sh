#!/bin/bash
# CreateKit build pipeline for Twinport (Android APK, macOS app, landing page, release artifacts).
set -eu
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

TARGET="${1:-all}"
VERSION="${TWINPORT_VERSION:-1.5.0}"
OUT="$ROOT/dist"

usage() {
  cat <<USAGE
CreateKit — Twinport build tool

Usage: createkit/build.sh [all|android|mac|site|test|release]

Targets:
  android   Build & sign android/Twinport.apk
  mac       Build & ad-hoc sign Twinport.app (bundles android/Twinport.apk)
  site      Build Cloudflare static assets into site/dist
  test      Run local unit tests and TLS companion fixture tests
  release   Build everything and package dist/Twinport-macOS.zip, dist/Twinport.apk, and SHA256SUMS.txt
  all       Run android, mac, and site (default)

Environment overrides:
  TWINPORT_VERSION        App version string (default: 1.3.0)
  TWINPORT_BUILD          macOS CFBundleVersion (default: 4)
  TWINPORT_KEYSTORE       Android signing keystore (default: ~/.android/ferry-local.p12)
  ANDROID_HOME            Android SDK path
  JAVA_HOME               JDK 17 path
USAGE
}

build_android() {
  echo "==> [CreateKit] Building Android companion APK"
  bash "$ROOT/android/build.sh"
  ls -lh "$ROOT/android/Twinport.apk"
}

build_mac() {
  if [ ! -f "$ROOT/android/Twinport.apk" ]; then
    build_android
  fi
  echo "==> [CreateKit] Building macOS Twinport.app (v$VERSION)"
  TWINPORT_VERSION="$VERSION" bash "$ROOT/build.sh"
  codesign --verify --deep --strict "$ROOT/Twinport.app"
  ls -ld "$ROOT/Twinport.app"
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
  ditto -c -k --keepParent "$ROOT/Twinport.app" "$OUT/Twinport-macOS.zip"
  cp "$ROOT/android/Twinport.apk" "$OUT/Twinport.apk"
  (
    cd "$OUT"
    shasum -a 256 Twinport-macOS.zip Twinport.apk > SHA256SUMS.txt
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
