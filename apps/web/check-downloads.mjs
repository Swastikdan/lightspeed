import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'

const html = await readFile('dist/downloads/index.html', 'utf8')
const releases = JSON.parse(await readFile('.release-snapshot', 'utf8'))
const base = 'https://github.com/Swastikdan/lightspeed/releases'
const anchors = html.match(/<a\s[^>]*>/g) ?? []
for (const name of [
  'Lightspeed.apk',
  'Lightspeed-Setup-win-x64.exe',
  'Lightspeed-macOS.dmg',
  'Lightspeed-macOS.zip',
]) {
  const link = anchors.find((tag) => tag.includes(`data-download="${name}"`))
  const release = releases.find((entry) => entry.assets.some((asset) => asset.name === name))
  const expected = release ? `${base}/download/${release.tag_name}/${name}` : base
  assert.equal(link?.match(/\shref="([^"]+)"/)?.[1], expected, name)
}
