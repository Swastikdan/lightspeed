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

for file in "$mac_zip" "$apk_file" "$sums_file"; do
  [[ -s "$file" ]] || { echo "Missing release asset: $file" >&2; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT

manifest="$work/update-manifest/update.json"
mkdir -p "$work/update-manifest"
LIGHTSPEED_MANIFEST_OUT="$manifest" \
  LIGHTSPEED_VERSION="$version" \
  LIGHTSPEED_TAG="$release_tag" \
  LIGHTSPEED_ORIGIN="$origin" \
  LIGHTSPEED_SUMS="$sums_file" \
  LIGHTSPEED_NOTES="$notes_file" \
  node -e '
const fs = require("node:fs");
const sums = fs.readFileSync(process.env.LIGHTSPEED_SUMS, "utf8");
const hashFor = (name) => {
  for (const line of sums.split(/\r?\n/)) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    const [hash, rawName] = trimmed.split(/\s+/, 2);
    const clean = (rawName || "").replace(/^\*/, "").replace(/^\.\//, "");
    if (/^[a-f0-9]{64}$/i.test(hash) && clean === name) return hash.toLowerCase();
  }
  throw new Error(`Missing SHA-256 entry for ${name}`);
};
const notesPath = process.env.LIGHTSPEED_NOTES;
const notes = notesPath && fs.existsSync(notesPath)
  ? fs.readFileSync(notesPath, "utf8").trim()
  : "";
const origin = process.env.LIGHTSPEED_ORIGIN;
const tag = process.env.LIGHTSPEED_TAG;
const manifest = {
  version: process.env.LIGHTSPEED_VERSION,
  tag,
  notes,
  macos: {
    channel: "macos-arm64",
    asset: "Lightspeed-macOS.zip",
    sha256: hashFor("Lightspeed-macOS.zip"),
    url: `${origin}/games/lightspeed/macos-arm64/${tag}`,
  },
  android: {
    channel: "android",
    asset: "Lightspeed.apk",
    sha256: hashFor("Lightspeed.apk"),
    url: `${origin}/games/lightspeed/android/${tag}`,
  },
};
fs.writeFileSync(process.env.LIGHTSPEED_MANIFEST_OUT, JSON.stringify(manifest, null, 2) + "\n");
'

curl --fail --silent --show-error --location --retry 2 --max-time 60 \
  'https://broth.itch.zone/butler/linux-amd64/15.24.0/archive/default' --output "$work/butler.zip"
unzip -q "$work/butler.zip" -d "$work"
chmod +x "$work/butler"

push_single() {
  local channel="$1"
  local src="$2"
  mkdir -p "$work/$channel"
  ln "$src" "$work/$channel/" 2>/dev/null || cp "$src" "$work/$channel/"
  "$work/butler" push "$work/$channel" "$target:$channel" --userversion "$release_tag"
}

push_single macos-arm64 "$mac_zip"
push_single android "$apk_file"
push_single checksums "$sums_file"
"$work/butler" push "$work/update-manifest" "$target:update-manifest" --userversion "$release_tag"
