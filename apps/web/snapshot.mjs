import { writeFile } from 'node:fs/promises'
import { stableReleases } from './src/releases.ts'

// Run before Turbo hashes the validation build. Offline builds get a separate key.
const releases = await stableReleases().catch(() => [])
await writeFile(new URL('./.release-snapshot', import.meta.url), JSON.stringify(releases))
