#!/bin/bash
set -eu
cd "$(dirname "$0")"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for dir in Sources ShareExtension Tests tools; do
  cp -R "$dir" "$tmp/"
done
swift format --configuration .swift-format --in-place --recursive "$tmp"
for dir in Sources ShareExtension Tests tools; do
  diff -ru "$dir" "$tmp/$dir"
done
