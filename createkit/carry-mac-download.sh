#!/usr/bin/env bash
set -euo pipefail

# Mac builds are staged locally, so a release can ship without one. Attach the last
# signed Mac downloads so the latest release still has them. The version goes in the
# filename because the website and Homebrew treat Lightspeed-macOS.* as a new build.
dist="${1:?Usage: createkit/carry-mac-download.sh <dist-dir> <notes-file>}"
notes="${2:?Missing release notes file}"
repo="${GITHUB_REPOSITORY:?}"

found="$(gh api "repos/$repo/releases?per_page=50" --jq '
  [.[] | select((.draft or .prerelease | not) and (.tag_name | test("^v[0-9]+\\.[0-9]+\\.[0-9]+$")))
    | .tag_name as $tag | .assets[] | select(.name | test("^Lightspeed-([0-9.]+-)?macOS\\.dmg$"))
    | "\($tag) \(.name)"][0] // empty')"
if [[ -z "$found" ]]; then
  echo "::warning::No earlier Mac app found. This release has no Mac download."
  exit 0
fi
read -r tag dmg <<< "$found"
version="${dmg#Lightspeed-}"
version="${version%macOS.dmg}"
version="${version%-}"
version="${version:-${tag#v}}"

work="$(mktemp -d)"
trap 'rm -rf -- "$work"' EXIT
gh release download "$tag" --repo "$repo" --dir "$work" \
  --pattern "$dmg" --pattern "${dmg%.dmg}.zip" --pattern SHA256SUMS.txt
for type in dmg zip; do
  name="${dmg%.dmg}.$type"
  expected="$(awk -v name="$name" '$2 == name { print $1 }' "$work/SHA256SUMS.txt")"
  actual="$(shasum -a 256 "$work/$name" | cut -d ' ' -f1)"
  if [[ -z "$expected" || "$actual" != "$expected" ]]; then
    echo "::error::$name does not match the checksum published in $tag"
    exit 1
  fi
  cp "$work/$name" "$dist/Lightspeed-$version-macOS.$type"
done

# shellcheck disable=SC2016 # Backticks are Markdown.
printf '\n### Mac app (still %s)\n\n- `Lightspeed-%s-macOS.dmg`\n- `Lightspeed-%s-macOS.zip`\n\nThis release has no new Mac app. These are the same signed downloads as in %s.\n' \
  "$version" "$version" "$version" "$version" >> "$notes"
echo "Carried Mac app $version from $tag"
