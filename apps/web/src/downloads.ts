const releasesUrl = 'https://github.com/Swastikdan/lightspeed/releases'
type Release = {
  tag_name: string
  draft: boolean
  prerelease: boolean
  assets: { name: string; size: number }[]
}

// Mac and Android ship independently. Use the first stable release of each file.
async function resolveDownloads() {
  const response = await fetch(
    'https://api.github.com/repos/Swastikdan/lightspeed/releases?per_page=100',
  )
  if (!response.ok) return
  const releases: Release[] = await response.json()
  const stable = releases.filter(
    (r) => !r.prerelease && !r.draft && /^v\d+\.\d+\.\d+$/.test(r.tag_name),
  )
  for (const link of document.querySelectorAll<HTMLAnchorElement>('a[data-download]')) {
    const name = link.dataset.download
    const release = stable.find((r) => r.assets.some((a) => a.name === name))
    const asset = release?.assets.find((a) => a.name === name)
    if (!release || !asset) {
      link.href = releasesUrl
      link.textContent = 'View available releases ↗'
      continue
    }
    const base = `${releasesUrl}/download/${release.tag_name}`
    link.href = `${base}/${name}`
    const label = document.querySelector<HTMLElement>(`[data-asset="${name}"]`)
    if (label) {
      const size =
        asset.size < 1000000
          ? `${Math.ceil(asset.size / 1000)} KB`
          : `${(asset.size / 1000000).toFixed(1)} MB`
      label.textContent = ` · ${release.tag_name} · ${size}`
    }
    const checksum = document.querySelector<HTMLAnchorElement>(`[data-sums="${name}"]`)
    if (checksum && release.assets.some((a) => a.name === 'SHA256SUMS.txt')) {
      checksum.href = `${base}/SHA256SUMS.txt`
      checksum.hidden = false
    }
  }
}

resolveDownloads().catch(() => {})
