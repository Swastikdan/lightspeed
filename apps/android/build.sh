#!/bin/bash
set -eu
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}
export PATH="$JAVA_HOME/bin:$sdk/build-tools/36.0.0:$PATH"
jar="$sdk/platforms/android-36/android.jar"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
compiled="$PWD/.native-build"
manifest=AndroidManifest.xml
sources=(src/local/lightspeed/*.java)
if [ "${1:-}" = fdroid ]; then
  compiled="$tmp/compiled"
  manifest="$tmp/AndroidManifest.xml"
  grep -vE 'REQUEST_INSTALL_PACKAGES|local\.lightspeed\.ApkProvider' AndroidManifest.xml > "$manifest"
  sources=(src/local/lightspeed/{Main,Server,ShareService}.java src/local/lightspeed/Nearby*.java fdroid/AppUpdates.java)
fi
if [ "${1:-}" != package ]; then
  rm -rf "$compiled/classes"
  mkdir -p "$compiled/classes" "$tmp/gen"
  aapt2 compile --dir res -o "$compiled/res.zip"
  aapt2 link "$compiled/res.zip" -I "$jar" --manifest "$manifest" --custom-package local.lightspeed --java "$tmp/gen" -o "$tmp/resources.apk"
  javac -source 11 -target 11 -classpath "$jar" -d "$compiled/classes" "${sources[@]}" "$tmp"/gen/local/lightspeed/*.java
  if [ "${1:-}" != fdroid ]; then
    javac -cp "$compiled/classes" -d "$tmp/tests" tests/ReleaseNotesTest.java
    java -cp "$compiled/classes:$tmp/tests" local.lightspeed.ReleaseNotesTest
  fi
  d8 --release --min-api 31 --lib "$jar" --output "$compiled" "$compiled"/classes/local/lightspeed/*.class
  if [ "${1:-}" = compile ]; then exit 0; fi
fi
mkdir -p dist
vname="${LIGHTSPEED_VERSION:-$(tr -d '[:space:]' < ../../VERSION)}"
vcode="${LIGHTSPEED_BUILD:-2}"
aapt2 link "$compiled/res.zip" -I "$jar" --manifest "$manifest" --replace-version --version-name "$vname" --version-code "$vcode" -o "$tmp/app.apk"
cp "$compiled/classes.dex" "$tmp/"
(cd "$tmp"; zip -9q app.apk classes.dex)
zipalign -f 4 "$tmp/app.apk" "$tmp/aligned.apk"
if [ "${1:-}" = fdroid ]; then
  cp "$tmp/aligned.apk" dist/Lightspeed-unsigned.apk
  exit 0
fi
keys="${LIGHTSPEED_KEYSTORE:-$HOME/.android/lightspeed-local.p12}"
alias_name="${LIGHTSPEED_KEY_ALIAS:-lightspeed}"
store_pass="${LIGHTSPEED_KEYSTORE_PASS:-android}"
key_pass="${LIGHTSPEED_KEY_PASS:-android}"
if [ ! -f "$keys" ]; then
  umask 077
  mkdir -p "$(dirname "$keys")"
  keytool -genkeypair -keystore "$keys" -alias "$alias_name" -keyalg RSA -keysize 3072 -validity 10000 -dname CN=Lightspeed -storepass "$store_pass" -keypass "$key_pass"
fi
apk=dist/Lightspeed.apk
apksigner sign --v4-signing-enabled false --ks "$keys" --ks-pass "pass:$store_pass" --key-pass "pass:$key_pass" --out "$apk" "$tmp/aligned.apk"
apksigner verify "$apk"
test "$(wc -c < "$apk")" -lt 1000000
