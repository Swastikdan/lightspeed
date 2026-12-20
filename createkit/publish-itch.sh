#!/usr/bin/env bash
set -euo pipefail

: "${BUTLER_API_KEY:?Set the ITCH_API_KEY Actions secret}"
dist_dir="${1:?Usage: createkit/publish-itch.sh <dist-dir> [notes-file]}"
notes_file="${2:-}"
version="${LIGHTSPEED_RELEASE_VERSION:?Set LIGHTSPEED_RELEASE_VERSION}"
build="${LIGHTSPEED_BUILD_NUMBER:?Set LIGHTSPEED_BUILD_NUMBER}"

if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "Invalid LIGHTSPEED_RELEASE_VERSION: $version" >&2
  exit 1
fi
if [[ ! "$build" =~ ^[0-9]+$ ]]; then
  echo "Invalid LIGHTSPEED_BUILD_NUMBER: $build" >&2
  exit 1
fi

release_tag="v${version}-build.${build}"
target="swastik-git-dev/lightspeed"
origin="${LIGHTSPEED_ITCH_DOWNLOAD_ORIGIN:-https://flux.swastik.workers.dev}"
origin="${origin%/}"
mac_zip="$dist_dir/Lightspeed-macOS.zip"
apk_file="$dist_dir/Lightspeed.apk"
sums_file="$dist_dir/SHA256SUMS.txt"

[[ -s "$sums_file" && ( -s "$mac_zip" || -s "$apk_file" ) ]] || exit 1

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

manifest="$work/update-manifest/update.json"
mkdir -p "$work/update-manifest"
if [[ ! -s "$mac_zip" || ! -s "$apk_file" ]]; then
  curl -fsSL --retry 3 --max-time 60 "$origin/games/lightspeed/update-manifest/latest" -o "$work/previous.json"
fi
node createkit/update-manifest.mjs "$dist_dir" "$notes_file" "$work/previous.json" \
  "$origin" "$version" "$release_tag" > "$manifest"

unset LIGHTSPEED_MAC_UPDATE_SIGNING_KEY
curl --fail --silent --show-error --location --retry 2 --max-time 60 \
  'https://broth.itch.zone/butler/linux-amd64/15.24.0/archive/default' --output "$work/butler.zip"
echo "bee1d708b5ed3dc7efcda3b5416ad5ca87a04d7e5fb6ebada510f3ba0cba3b69  $work/butler.zip" | sha256sum -c -
unzip -q "$work/butler.zip" -d "$work"
chmod +x "$work/butler"

push_single() {
  local channel="$1"
  local src="$2"
  mkdir -p "$work/$channel"
  ln "$src" "$work/$channel/" 2>/dev/null || cp "$src" "$work/$channel/"
  "$work/butler" push "$work/$channel" "$target:$channel" --userversion "$release_tag"
}

if [[ -s "$mac_zip" ]]; then push_single macos-arm64 "$mac_zip"; fi
if [[ -s "$apk_file" ]]; then push_single android "$apk_file"; fi
push_single checksums "$sums_file"
"$work/butler" push "$work/update-manifest" "$target:update-manifest" --userversion "$release_tag"
