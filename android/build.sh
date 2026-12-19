#!/bin/bash
set -eu
cd "$(dirname "$0")"
sdk=${ANDROID_HOME:-/opt/homebrew/share/android-commandlinetools}
export JAVA_HOME=${JAVA_HOME:-/opt/homebrew/opt/openjdk@17}
export PATH="$JAVA_HOME/bin:$sdk/build-tools/36.0.0:$PATH"
jar="$sdk/platforms/android-36/android.jar"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/classes" "$tmp/gen"
aapt2 compile --dir res -o "$tmp/res.zip"
version_args=()
if [ -n "${LIGHTSPEED_VERSION:-${GALILEO_VERSION:-}}" ] || [ -n "${LIGHTSPEED_BUILD:-${GALILEO_BUILD:-}}" ]; then
  vname="${LIGHTSPEED_VERSION:-${GALILEO_VERSION:-}}"
  vcode="${LIGHTSPEED_BUILD:-${GALILEO_BUILD:-}}"
  version_args+=(--replace-version)
  [ -n "$vname" ] && version_args+=(--version-name "$vname")
  [ -n "$vcode" ] && version_args+=(--version-code "$vcode")
fi
aapt2 link "$tmp/res.zip" -I "$jar" --manifest AndroidManifest.xml ${version_args[@]+"${version_args[@]}"} --java "$tmp/gen" -o "$tmp/app.apk"
javac -source 11 -target 11 -classpath "$jar" -d "$tmp/classes" src/local/ferry/*.java "$tmp"/gen/local/ferry/*.java
d8 --min-api 30 --lib "$jar" --output "$tmp" "$tmp"/classes/local/ferry/*.class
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
apksigner sign --v4-signing-enabled false --ks "$keys" --ks-pass "pass:$store_pass" --key-pass "pass:$key_pass" --out Lightspeed.apk "$tmp/aligned.apk"
apksigner verify Lightspeed.apk
