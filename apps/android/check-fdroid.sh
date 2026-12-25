#!/bin/bash
set -eu
cd "$(dirname "$0")"
bash build.sh fdroid
apk=dist/Lightspeed-unsigned.apk
tools="${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}/build-tools/36.0.0"
badging=$("$tools/aapt2" dump badging "$apk")
grep -F "package: name='local.lightspeed'" <<< "$badging"
manifest=$("$tools/aapt2" dump xmltree "$apk" --file AndroidManifest.xml)
dex=$(unzip -p "$apk" classes.dex | strings)
if grep -Eq 'REQUEST_INSTALL_PACKAGES|ApkProvider|local.lightspeed.updates' <<< "$manifest" ||
   grep -Eq 'flux\.swastik|ApkProvider|local/lightspeed/Updates;|MANAGE_UNKNOWN_APP_SOURCES' <<< "$dex" ||
   "$tools/apksigner" verify "$apk" >/dev/null 2>&1; then
  echo 'F-Droid requires an unsigned APK without the self-updater' >&2
  exit 1
fi
