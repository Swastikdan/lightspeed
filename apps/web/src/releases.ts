export const releasesUrl = 'https://github.com/Swastikdan/lightspeed/releases'
type Release = {
  tag_name: string
  body: string | null
  published_at: string
  draft: boolean
  prerelease: boolean
  assets: { name: string; size: number }[]
}

export async function stableReleases() {
  const response = await fetch(
    'https://api.github.com/repos/Swastikdan/lightspeed/releases?per_page=100',
    { signal: AbortSignal.timeout(8000) },
  )
  if (!response.ok) return []
  const releases: Release[] = await response.json()
  return releases.filter((r) => !r.prerelease && !r.draft && /^v\d+\.\d+\.\d+$/.test(r.tag_name))
}
