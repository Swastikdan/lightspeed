import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { generateKeyPairSync, verify } from 'node:crypto'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { test } from 'node:test'
import { fileURLToPath } from 'node:url'

test('partial releases preserve the other platform across legacy and split manifests', (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'lightspeed-release-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const previous = join(dir, 'previous.json')
  const script = fileURLToPath(new URL('./update-manifest.mjs', import.meta.url))
  const apk = 'Lightspeed.apk'
  const zip = 'Lightspeed-macOS.zip'
  const { privateKey, publicKey } = generateKeyPairSync('ed25519')
  const pem = privateKey.export({ format: 'pem', type: 'pkcs8' })
  function publish(build, files) {
    const version = `0.0.${build}`
    const sums = files.map((name) => `${String(build).repeat(64)}  ${name}\n`)
    writeFileSync(join(dir, 'SHA256SUMS.txt'), sums.join(''))
    for (const file of files) writeFileSync(join(dir, file), 'fixture')
    const result = execFileSync(
      process.execPath,
      [script, dir, '', previous, 'https://example.com', version, `v${version}-build.${build}`],
      { env: { ...process.env, LIGHTSPEED_MAC_UPDATE_SIGNING_KEY: pem } },
    )
    for (const file of files) rmSync(join(dir, file))
    return JSON.parse(result)
  }
  const first = publish(1, [apk, zip])
  const mac = first.macos
  const payload = Buffer.from(
    ['Lightspeed macOS v1', mac.version, mac.sha256, mac.url, mac.notes].join('\n'),
  )
  assert.ok(verify(null, payload, publicKey, Buffer.from(mac.signature, 'base64')))
  delete first.android.version
  writeFileSync(previous, JSON.stringify(first))
  const second = publish(2, [zip])
  assert.deepEqual(second.android, { ...first.android, version: first.version })
  assert.equal(second.macos.version, '0.0.2')
  writeFileSync(previous, JSON.stringify(second))
  const third = publish(3, [apk])
  writeFileSync(previous, JSON.stringify(third))
  assert.deepEqual(publish(4, [zip]).android, third.android)
  assert.deepEqual(third.macos, second.macos)
  assert.equal(third.android.version, '0.0.3')
  assert.equal(third.android.sha256, '3'.repeat(64))
})
