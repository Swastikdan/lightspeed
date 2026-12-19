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
disable_self_update="${LIGHTSPEED_DISABLE_SELF_UPDATE:-0}"
manifest="AndroidManifest.xml"
self_update_enabled=true
if [ "$disable_self_update" = "1" ] || [ "$disable_self_update" = "true" ]; then
  self_update_enabled=false
  grep -v -E 'android\.permission\.REQUEST_INSTALL_PACKAGES|local\.lightspeed\.ApkProvider' AndroidManifest.xml > "$tmp/AndroidManifest.xml"
  manifest="$tmp/AndroidManifest.xml"
fi
if [ "${1:-}" != package ]; then
  rm -rf "$compiled/classes"
  mkdir -p "$compiled/classes" "$tmp/gen/local/lightspeed"
  cat > "$tmp/gen/local/lightspeed/BuildConfig.java" <<EOF
package local.lightspeed;

final class BuildConfig {
  static final boolean SELF_UPDATE_ENABLED = $self_update_enabled;
}
EOF
  aapt2 compile --dir res -o "$compiled/res.zip"
  aapt2 link "$compiled/res.zip" -I "$jar" --manifest "$manifest" --custom-package local.lightspeed --java "$tmp/gen" -o "$tmp/resources.apk"
  javac -source 11 -target 11 -classpath "$jar" -d "$compiled/classes" src/local/lightspeed/*.java "$tmp"/gen/local/lightspeed/*.java
  d8 --min-api 30 --lib "$jar" --output "$compiled" "$compiled"/classes/local/lightspeed/*.class
  if [ "${1:-}" = compile ]; then exit 0; fi
fi
mkdir -p dist
vname="${LIGHTSPEED_VERSION:-${GALILEO_VERSION:-$(tr -d '[:space:]' < ../../VERSION)}}"
vcode="${LIGHTSPEED_BUILD:-${GALILEO_BUILD:-2}}"
aapt2 link "$compiled/res.zip" -I "$jar" --manifest "$manifest" --replace-version --version-name "$vname" --version-code "$vcode" -o "$tmp/app.apk"
cp "$compiled/classes.dex" "$tmp/"
(cd "$tmp"; zip -q app.apk classes.dex)
zipalign -f 4 "$tmp/app.apk" "$tmp/aligned.apk"
keys="${LIGHTSPEED_KEYSTORE:-${GALILEO_KEYSTORE:-${TWINPORT_KEYSTORE:-$HOME/.android/ferry-local.p12}}}"
alias_name="${LIGHTSPEED_KEY_ALIAS:-${GALILEO_KEY_ALIAS:-${TWINPORT_KEY_ALIAS:-ferry}}}"
store_pass="${LIGHTSPEED_KEYSTORE_PASS:-${GALILEO_KEYSTORE_PASS:-${TWINPORT_KEYSTORE_PASS:-android}}}"
key_pass="${LIGHTSPEED_KEY_PASS:-${GALILEO_KEY_PASS:-${TWINPORT_KEY_PASS:-android}}}"
if [ ! -f "$keys" ]; then
  umask 077
  mkdir -p "$(dirname "$keys")"
  keytool -genkeypair -keystore "$keys" -alias "$alias_name" -keyalg RSA -keysize 3072 -validity 10000 -dname CN=Lightspeed -storepass "$store_pass" -keypass "$key_pass"
fi
apksigner sign --v4-signing-enabled false --ks "$keys" --ks-pass "pass:$store_pass" --key-pass "pass:$key_pass" --out dist/Lightspeed.apk "$tmp/aligned.apk"
apksigner verify dist/Lightspeed.apk
