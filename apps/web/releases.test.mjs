import assert from 'node:assert/strict'
import test from 'node:test'
import { stableReleases } from './src/releases.ts'

test('downloads skip draft, preview and malformed tags even when they appear first', async (t) => {
  const stable = { tag_name: 'v1.2.3', assets: [{ name: 'Lightspeed.apk' }] }
  t.mock.method(globalThis, 'fetch', async () =>
    Response.json([
      { ...stable, draft: true },
      { ...stable, prerelease: true },
      { ...stable, tag_name: 'v2.0.0-rc1' },
      stable,
    ]),
  )
  assert.deepEqual(await stableReleases(), [stable])
})

test('rate limiting leaves the static download fallback in place', async (t) => {
  t.mock.method(globalThis, 'fetch', async () => new Response(null, { status: 403 }))
  assert.deepEqual(await stableReleases(), [])
})
