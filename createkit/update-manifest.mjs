import { sign } from 'node:crypto'
import { existsSync, readFileSync } from 'node:fs'
import { join } from 'node:path'

const [dist, notesPath, previousPath, origin, version, tag] = process.argv.slice(2)
const notes = notesPath ? readFileSync(notesPath, 'utf8').trim() : ''
const previous = existsSync(previousPath) ? JSON.parse(readFileSync(previousPath, 'utf8')) : {}
const sums = new Map()
for (const line of readFileSync(join(dist, 'SHA256SUMS.txt'), 'utf8').split(/\r?\n/)) {
  const match = /^([a-f0-9]{64})\s+\*?(?:\.\/)?(\S+)$/i.exec(line)
  if (match) sums.set(match[2], match[1].toLowerCase())
}

function platform(key, channel, asset) {
  const prefix = `${origin}/games/lightspeed/${channel}/`
  if (existsSync(join(dist, asset))) {
    const sha256 = sums.get(asset)
    if (!sha256) throw new Error(`Missing checksum for ${asset}`)
    return { version, channel, asset, sha256, url: prefix + tag, notes }
  }

  const old = previous[key]
  const oldVersion = old?.version ?? previous.version
  if (
    old?.asset !== asset ||
    old.channel !== channel ||
    !/^[a-f0-9]{64}$/.test(old.sha256) ||
    !/^\d+\.\d+\.\d+$/.test(oldVersion) ||
    old.url !== `${prefix}v${oldVersion}-build.${oldVersion.split('.').at(-1)}`
  ) {
    throw new Error(`Invalid previous ${key} manifest`)
  }
  return { ...old, version: oldVersion, notes: old.notes ?? previous.notes }
}

const manifest = {
  version,
  tag,
  notes,
  macos: platform('macos', 'macos-arm64', 'Lightspeed-macOS.zip'),
  android: platform('android', 'android', 'Lightspeed.apk'),
}
if (existsSync(join(dist, manifest.macos.asset))) {
  const mac = manifest.macos
  const payload = ['Lightspeed macOS v1', mac.version, mac.sha256, mac.url, mac.notes].join('\n')
  mac.signature = sign(
    null,
    Buffer.from(payload),
    process.env.LIGHTSPEED_MAC_UPDATE_SIGNING_KEY,
  ).toString('base64')
}
console.log(JSON.stringify(manifest, null, 2))
