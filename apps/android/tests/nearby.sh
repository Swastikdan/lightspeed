#!/bin/bash
# Exercise production Java code against the same Go peer used by the Swift tests,
# plus behavioral tests for Nearby edge cases and Updates manifest verification.
set -euo pipefail
cd "$(dirname "$0")/.."
cache="node_modules/.cache/test-jars"
mkdir -p "$cache"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fetch() {
  local dest="$cache/$2.jar"
  if [ ! -f "$dest" ] || ! echo "$3  $dest" | shasum -a 256 -c - >/dev/null 2>&1; then
    local downloaded=0
    local urls=(
      "https://repo.maven.apache.org/maven2/$1.jar"
      "https://maven-central.storage-download.googleapis.com/maven2/$1.jar"
    )
    for url in "${urls[@]}"; do
      if curl --fail --silent --show-error --retry 2 --retry-all-errors "$url" -o "$dest.part" &&
         echo "$3  $dest.part" | shasum -a 256 -c - >/dev/null 2>&1; then
        downloaded=1
        break
      fi
    done
    if [ "$downloaded" -ne 1 ]; then
      rm -f "$dest.part"
      echo "Failed to download verified $2.jar" >&2
      exit 1
    fi
    mv "$dest.part" "$dest"
  fi
  cp "$dest" "$tmp/$2.jar"
}
fetch org/conscrypt/conscrypt-openjdk-uber/2.5.2/conscrypt-openjdk-uber-2.5.2 tls eaf537d98e033d0f0451cd1b8cc74e02d7b55ec882da63c88060d806ba89c348
fetch com/vaadin/external/google/android-json/0.0.20131108.vaadin1/android-json-0.0.20131108.vaadin1 json dfb7bae2f404cfe0b72b4d23944698cb716b7665171812a0a4d0f5926c0fac79
mkdir "$tmp/go"
cp -R ../nearby/internal "$tmp/go/"
cp ../nearby/{go.mod,*.go} ../macos/Tests/Nearby/interop_test.go "$tmp/go/"
if [ "${LIGHTSPEED_NATIVE_NEARBY:-0}" = 1 ]; then
  # Keep cgo's relative include and library paths identical to the workspace.
  mkdir -p "$tmp/core/target"
  cp ../core/transfer.h "$tmp/core/"
  ln -s "$PWD/../core/target/release" "$tmp/core/target/release"
  export LD_LIBRARY_PATH="$tmp/core/target/release:${LD_LIBRARY_PATH:-}"
  (cd "$tmp/go" && go test -tags nativecore -c -o "$tmp/interop")
else
  (cd "$tmp/go" && go test -c -o "$tmp/interop")
fi
javac -cp "$tmp/*" -d "$tmp" \
  src/local/lightspeed/Nearby*.java \
  tests/NearbyTest.java \
  tests/NearbyBehaviorTest.java \
  tests/NearbyConformanceTest.java
timeout 90 java -ea -cp "$tmp:$tmp/*" local.lightspeed.NearbyTest "$tmp"
timeout 60 java -ea -cp "$tmp:$tmp/*" local.lightspeed.NearbyBehaviorTest "$tmp"
timeout 30 java -ea -cp "$tmp:$tmp/*" local.lightspeed.NearbyConformanceTest ../nearby/conformance/vectors.json

# Minimal test-only Android API stubs so UpdatesBehaviorTest runs on standard JDK without Robolectric.
mkdir -p "$tmp/stubs/android/net" "$tmp/stubs/android/content/pm"
cat > "$tmp/stubs/android/net/Uri.java" <<'JAVA'
package android.net;
public final class Uri {
  private final String raw;
  private Uri(String raw) { this.raw = raw; }
  public static Uri parse(String s) { return new Uri(s); }
  public String toString() { return raw; }
}
JAVA
cat > "$tmp/stubs/android/content/Context.java" <<'JAVA'
package android.content;
import android.content.pm.PackageManager;
import java.io.File;
public class Context {
  public File getCacheDir() { throw new UnsupportedOperationException(); }
  public String getPackageName() { return "local.lightspeed"; }
  public PackageManager getPackageManager() { throw new UnsupportedOperationException(); }
}
JAVA
cat > "$tmp/stubs/android/content/pm/Signature.java" <<'JAVA'
package android.content.pm;
public class Signature {}
JAVA
cat > "$tmp/stubs/android/content/pm/SigningInfo.java" <<'JAVA'
package android.content.pm;
public class SigningInfo {
  public Signature[] getApkContentsSigners() { return new Signature[0]; }
}
JAVA
cat > "$tmp/stubs/android/content/pm/PackageInfo.java" <<'JAVA'
package android.content.pm;
public class PackageInfo {
  public String packageName;
  public String versionName;
  public SigningInfo signingInfo;
}
JAVA
cat > "$tmp/stubs/android/content/pm/PackageManager.java" <<'JAVA'
package android.content.pm;
public class PackageManager {
  public static final int GET_SIGNING_CERTIFICATES = 0x08000000;
  public PackageInfo getPackageArchiveInfo(String path, int flags) { return null; }
  public PackageInfo getPackageInfo(String pkg, int flags) { return null; }
}
JAVA
mkdir -p "$tmp/updates" "$tmp/stubs/local/lightspeed"
cat > "$tmp/stubs/local/lightspeed/ApkProvider.java" <<'JAVA'
package local.lightspeed;
import android.content.Context;
import java.io.File;
final class ApkProvider {
  static File updateFile(Context c) { return new File(c.getCacheDir(), "Lightspeed.apk"); }
}
JAVA
javac -cp "$tmp/json.jar" -d "$tmp/updates" \
  "$tmp"/stubs/android/net/*.java \
  "$tmp"/stubs/android/content/*.java \
  "$tmp"/stubs/android/content/pm/*.java \
  "$tmp"/stubs/local/lightspeed/ApkProvider.java \
  src/local/lightspeed/ReleaseNotes.java \
  src/local/lightspeed/Updates.java \
  tests/UpdatesBehaviorTest.java
timeout 30 java -ea -cp "$tmp/updates:$tmp/json.jar" local.lightspeed.UpdatesBehaviorTest
