#!/bin/bash
# Run the desktop protocol tests against the precompiled Android fixture.
set -eu
cd "$(dirname "$0")/../../.."
tmp=$(mktemp -d)
mkdir "$tmp/shared"
keytool -genkeypair -alias test -keyalg EC -groupname secp256r1 -storepass fixture -keystore "$tmp/key.p12" -dname CN=fixture >/dev/null 2>&1
java -cp "${LIGHTSPEED_FIXTURE_JAR:-apps/android/dist/fixture.jar}" local.lightspeed.Fixture "$tmp/key.p12" "$tmp/shared" > "$tmp/pin" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; rm -rf "$tmp"' EXIT
dotnet build apps/windows/Tests/Wire.csproj
dotnet run --project apps/windows/Tests/Wire.csproj --no-build -- "$(head -1 "$tmp/pin")" "$tmp/shared"
