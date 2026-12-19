import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFile, mkdir, readFile, rm, writeFile } from 'node:fs/promises'
import { fileURLToPath } from 'node:url'

const siteDir = fileURLToPath(new URL('.', import.meta.url))
process.chdir(siteDir)

const prepareOnly = process.argv.includes('--prepare-only')

await mkdir('public/screenshots', { recursive: true })
for (const file of ['icon.svg', 'icon-dark.svg', 'mark.svg', 'mark-dark.svg']) {
  await copyFile(file, `public/${file}`)
}
for (const shot of ['macos-home.png', 'android-home.png', 'android-access-gate.png']) {
  await copyFile(`../../docs/screenshots/${shot}`, `public/screenshots/${shot}`)
}

// Keep generating a subtle dark monochrome range asset for artifact parity.
let seed = 275
function random() {
  seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0
  return seed / 2 ** 32
}
function ridge(heights, color, trees = 0) {
  let path = 'M0 600'
  for (let x = 0; x < 1800; x += 2) {
    const position = (x * (heights.length - 1)) / 1800
    const i = Math.floor(position)
    const y = Math.round(
      heights[i] +
        (heights[i + 1] - heights[i]) * (position - i) +
        5 * Math.sin(x / 16 + heights[0]) +
        3 * Math.cos(x / 6) +
        random() * 4,
    )
    path += `L${x} ${y}`
    if (trees && random() < 0.52) {
      const h = Math.round(trees * (0.18 + random() ** 3))
      path += `l2 -${h} 3 ${h}`
    }
  }
  return `<path fill="${color}" d="${path}L1800 600Z"/>`
}
await writeFile(
  'public/range.svg',
  `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1800 600" preserveAspectRatio="none">
${ridge([131, 165, 106, 156, 176, 120, 187, 213, 240, 207, 194, 162, 123, 176, 141, 82, 146, 102, 130], '#161618')}
${ridge([180, 205, 172, 234, 207, 269, 225, 266, 284, 280, 259, 226, 259, 207, 239, 168, 202, 150, 180], '#131315')}
${ridge([192, 254, 267, 297, 351, 369, 310, 282, 332, 284, 261, 210, 232], '#101012', 9)}
${ridge([303, 314, 378, 428, 473, 408, 352, 321, 272], '#0e0e10', 18)}
${ridge([364, 424, 495, 525, 540, 514, 459, 410, 376], '#0c0c0d', 36)}
${ridge([477, 508, 574, 600, 620, 600, 588, 498, 455], '#0a0a0b', 62)}
</svg>`,
)

if (prepareOnly) {
  process.exit(0)
}

await rm('dist', { recursive: true, force: true })

await new Promise((res, rej) => {
  const child = spawn('astro', ['build'], {
    stdio: 'inherit',
    cwd: siteDir,
    shell: process.platform === 'win32',
  })
  child.on('error', rej)
  child.on('exit', (code) => {
    if (code === 0) res()
    else rej(new Error(`astro build exited with code ${code}`))
  })
})

// Astro inlines small scripts. Allow only the exact scripts in this build.
const html = await readFile('dist/index.html', 'utf8')
const scripts = Array.from(
  html.matchAll(/<script\b[^>]*>([\s\S]*?)<\/script>/gi),
  ([, body]) => `'sha256-${createHash('sha256').update(body).digest('base64')}'`,
)
await writeFile(
  'dist/_headers',
  `/*
  Content-Security-Policy: default-src 'self'; script-src 'self' ${scripts.join(' ')}; style-src 'self' https://fonts.googleapis.com; font-src 'self' https://fonts.gstatic.com; img-src 'self' data:; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'
  X-Content-Type-Options: nosniff
  Referrer-Policy: no-referrer
  Permissions-Policy: camera=(), microphone=(), geolocation=()
`,
)
