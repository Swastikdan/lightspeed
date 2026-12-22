#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
# Checks the index so ignored files added with git add -f also fail CI.
files=$(git ls-files -- ':(glob)**/.DS_Store' ':(glob)**/*.app/**' ':(glob)**/*.apk' \
  ':(glob)**/*.jks' ':(glob)**/*.keystore' ':(glob)**/*.p12' ':(glob)**/*.pfx' \
  ':(glob)**/dist/**' ':(glob)**/node_modules/**' ':(glob)**/.native-build/**' \
  ':(glob)**/.turbo/**' ':(glob)**/.astro/**' 'apps/web/public')
if [ -n "$files" ]; then
  printf 'Generated files are tracked by Git:\n%s\n' "$files" >&2
  exit 1
fi
