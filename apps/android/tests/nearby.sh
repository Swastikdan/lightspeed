#!/bin/bash
# Exercise production Java code against the same Go peer used by the Swift tests.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
  curl --fail --silent --show-error --retry 3 "https://repo.maven.apache.org/maven2/$1.jar" -o "$tmp/$2.jar"
  echo "$3  $tmp/$2.jar" | shasum -a 256 -c -
}
fetch org/conscrypt/conscrypt-openjdk-uber/2.5.2/conscrypt-openjdk-uber-2.5.2 tls eaf537d98e033d0f0451cd1b8cc74e02d7b55ec882da63c88060d806ba89c348
fetch com/vaadin/external/google/android-json/0.0.20131108.vaadin1/android-json-0.0.20131108.vaadin1 json dfb7bae2f404cfe0b72b4d23944698cb716b7665171812a0a4d0f5926c0fac79
mkdir "$tmp/go"
cp ../nearby/{go.mod,*.go} ../macos/Tests/Nearby/interop_test.go "$tmp/go/"
(cd "$tmp/go" && go test -c -o "$tmp/interop")
javac -cp "$tmp/*" -d "$tmp" src/local/lightspeed/Nearby*.java tests/NearbyTest.java
timeout 90 java -ea -cp "$tmp:$tmp/*" local.lightspeed.NearbyTest "$tmp"
