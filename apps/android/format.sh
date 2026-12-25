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
  urls=(
    "https://github.com/google/google-java-format/releases/download/v$version/google-java-format-$version-all-deps.jar"
    "https://repo.maven.apache.org/maven2/com/google/googlejavaformat/google-java-format/$version/google-java-format-$version-all-deps.jar"
  )
  downloaded=0
  for url in "${urls[@]}"; do
    if curl -fsSL --retry 3 --retry-all-errors "$url" -o "$tmp" && verify "$tmp"; then
      downloaded=1
      break
    fi
  done
  if [ "$downloaded" -ne 1 ]; then
    echo "Failed to download verified google-java-format $version jar" >&2
    exit 1
  fi
  mv "$tmp" "$jar"
fi
case "${1:-check}" in
  check) args=(--dry-run --set-exit-if-changed) ;;
  write) args=(--replace) ;;
  *) exit 2 ;;
esac
find src tests fdroid -name '*.java' -print0 | xargs -0 "${JAVA_HOME:+$JAVA_HOME/bin/}java" -jar "$jar" "${args[@]}"
