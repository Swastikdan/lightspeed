#!/usr/bin/env bash
# Android builds concurrently. Wait only at the point where packaging needs it.
set -euo pipefail
mkdir -p apps/android/dist
for attempt in {1..60}; do
  artifact=$(gh api "repos/$GITHUB_REPOSITORY/actions/runs/$SOURCE_RUN/artifacts?name=lightspeed-android" --jq '.artifacts[0].id // empty')
  if [[ -n "$artifact" ]]; then
    gh run download "$SOURCE_RUN" -n lightspeed-android -D apps/android/dist
    echo "APK_ARTIFACT=$artifact"
    echo "APK_DIGEST=$(shasum -a 256 apps/android/dist/Lightspeed.apk | cut -d' ' -f1)"
    exit 0
  fi
  sleep 15
done
echo "Timed out waiting for the companion APK" >&2
exit 1
