import { releasesUrl, stableReleases } from './releases'

// Astro builds before GitHub finishes publishing. Keep these working links when
// the browser can't refresh them, including for platforms that ship separately.
export const snapshot = await stableReleases().catch(() => [])

export function downloadUrl(name: string) {
  const release = snapshot.find((entry) => entry.assets.some((asset) => asset.name === name))
  if (release) return `${releasesUrl}/download/${release.tag_name}/${name}`
  return releasesUrl
}
