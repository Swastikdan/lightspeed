#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
app="$PWD/apps/macos/dist/Lightspeed.app"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swift apps/macos/tools/installer.swift "$tmp"
python=python3
if ! python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))'; then
  python="$(brew --prefix python@3.12)/bin/python3.12"
  if [[ ! -x "$python" ]]; then
    echo "DMG packaging requires Python 3.11 or newer (brew install python@3.12)" >&2
    exit 1
  fi
fi
"$python" -m venv "$tmp/env"
"$tmp/env/bin/python" -m pip install --quiet --disable-pip-version-check dmgbuild==2.0.0 ds_store==1.3.4 mac_alias==2.2.4
"$tmp/env/bin/dmgbuild" -s apps/macos/tools/dmg.py -D app="$app" -D art="$tmp" Lightspeed "$tmp/installer.dmg"
hdiutil verify "$tmp/installer.dmg"
mkdir "$tmp/mount"
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/mount" "$tmp/installer.dmg"
trap 'hdiutil detach "$tmp/mount" && rm -rf "$tmp"' EXIT
codesign --verify --deep --strict "$tmp/mount/Lightspeed.app"
test "$(readlink "$tmp/mount/Applications")" = /Applications
test -s "$tmp/mount/.background.tiff"
test -s "$tmp/mount/.DS_Store"
hdiutil detach "$tmp/mount"
trap 'rm -rf "$tmp"' EXIT
mkdir -p dist
mv "$tmp/installer.dmg" dist/Lightspeed-macOS.dmg
