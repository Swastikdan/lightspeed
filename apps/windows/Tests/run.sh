#!/bin/bash
# Run the desktop protocol tests against the Android fixture.
set -eu
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
mkdir "$tmp/shared"
fixture=${LIGHTSPEED_FIXTURE_JAR:-$tmp}
if [ -z "${LIGHTSPEED_FIXTURE_JAR:-}" ]; then
  javac -d "$tmp" apps/android/src/local/lightspeed/Server.java apps/android/tests/Fixture.java
fi
cargo build --locked --manifest-path apps/core/Cargo.toml
export LD_LIBRARY_PATH="$PWD/apps/core/target/debug:${LD_LIBRARY_PATH:-}"
export DYLD_LIBRARY_PATH="$PWD/apps/core/target/debug:${DYLD_LIBRARY_PATH:-}"
export PATH="$PWD/apps/core/target/debug:$PATH"
dotnet build apps/windows/Tests/Wire.csproj
keytool -genkeypair -alias test -keyalg EC -groupname secp256r1 -storepass fixture -keystore "$tmp/key.p12" -dname CN=fixture >/dev/null 2>&1
java -cp "$fixture" local.lightspeed.Fixture "$tmp/key.p12" "$tmp/shared" > "$tmp/pin" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; rm -rf "$tmp"' EXIT
for _ in {1..100}; do
  test "$(wc -l < "$tmp/pin")" -ge 2 && break
  sleep 0.1
done
test "$(wc -l < "$tmp/pin")" -ge 2 || { echo "Fixture failed to start" >&2; exit 1; }
dotnet run --project apps/windows/Tests/Wire.csproj --no-build -- "$(head -1 "$tmp/pin" | tr -d "\r")" "$tmp/shared" "$(sed -n '2p' "$tmp/pin" | tr -d "\r")"
