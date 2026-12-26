import { releasesUrl, stableReleases } from './releases'

async function resolveDownloads() {
  const stable = await stableReleases()
  if (!stable.length) return
  const latest = document.querySelector('[data-latest]')
  if (latest) latest.textContent = stable[0].tag_name
  for (const link of document.querySelectorAll<HTMLAnchorElement>('a[data-download]')) {
    const name = link.dataset.download
    const isAndroid = name === 'Lightspeed.apk'
    const release = stable.find((r) => r.assets.some((a) => a.name === name))
    const asset = release?.assets.find((a) => a.name === name)
    if (!release || !asset) {
      if (isAndroid) continue
      link.href = releasesUrl
      link.textContent = 'View available releases ↗'
      continue
    }
    const base = `${releasesUrl}/download/${release.tag_name}`
    link.href = `${base}/${asset.name}`
    const label = document.querySelector<HTMLElement>(`[data-asset="${name}"]`)
    if (label) {
      const size =
        asset.size < 1000000
          ? `${Math.ceil(asset.size / 1000)} KB`
          : `${(asset.size / 1000000).toFixed(isAndroid ? 2 : 1)} MB`
      label.textContent = `${latest ? '' : ' · '}${release.tag_name} · ${size}`
    }
    const checksum = document.querySelector<HTMLAnchorElement>(`[data-sums="${name}"]`)
    if (checksum && release.assets.some((a) => a.name === 'SHA256SUMS.txt')) {
      checksum.href = `${base}/SHA256SUMS.txt`
      checksum.hidden = false
    }
  }
}

resolveDownloads().catch(() => {})
