#!/bin/bash
set -eu
cd "$(dirname "$0")"
version=1.22.0
sha=16b2a1ee938686c8b1d88abf19eb83dfd0d623cee9de6fc6d09980214f816d3f
jar="node_modules/.cache/google-java-format-$version.jar"
verify() { printf '%s  %s\n' "$sha" "$1" | shasum -a 256 --check --status; }
if [ ! -f "$jar" ] || ! verify "$jar"; then
  mkdir -p "$(dirname "$jar")"
  tmp=$(mktemp)
  trap 'rm -f "$tmp"' EXIT
  curl -fsSL --retry 3 "https://repo.maven.apache.org/maven2/com/google/googlejavaformat/google-java-format/$version/google-java-format-$version-all-deps.jar" -o "$tmp"
  verify "$tmp"
  mv "$tmp" "$jar"
fi
case "${1:-check}" in
  check) args=(--dry-run --set-exit-if-changed) ;;
  write) args=(--replace) ;;
  *) exit 2 ;;
esac
find src tests -name '*.java' -print0 | xargs -0 "${JAVA_HOME:+$JAVA_HOME/bin/}java" -jar "$jar" "${args[@]}"
