#!/bin/bash
# Run offline behavioral tests for pure-Java Android components (Server, ReleaseNotes).
# Requires only JDK 11+ and keytool (no Android SDK or network access).
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
javac -source 11 -target 11 -Xlint:deprecation -d "$tmp" \
  src/local/lightspeed/Server.java \
  src/local/lightspeed/ReleaseNotes.java \
  tests/ReleaseNotesTest.java \
  tests/ReleaseNotesBehaviorTest.java \
  tests/ServerBehaviorTest.java
timeout 60 java -ea -cp "$tmp" local.lightspeed.ReleaseNotesTest
timeout 60 java -ea -cp "$tmp" local.lightspeed.ReleaseNotesBehaviorTest
timeout 60 java -ea -cp "$tmp" local.lightspeed.ServerBehaviorTest
