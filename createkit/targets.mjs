import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { appendFileSync } from 'node:fs'

const git = (...args) => execFileSync('git', args, { maxBuffer: 32 * 1024 * 1024 })
const shared = ['package.json', 'pnpm-lock.yaml', 'pnpm-workspace.yaml', 'turbo.json', 'VERSION']
const inputs = {
  android: ['apps/android', 'apps/nearby'],
  macos: [
    'apps/macos',
    'apps/core',
    'apps/nearby',
    'apps/android/tests',
    'apps/android/src/local/lightspeed/Server.java',
  ],
  web: ['apps/web', 'docs/screenshots'],
  scripts: ['createkit', '.github/workflows', '.circleci', 'apps/web/biome.json'],
}
const ci = ['.github/actions', '.github/workflows/ci.yml', 'createkit/check-tracked.sh']
const macCI = [
  '.circleci',
  '.github/workflows/macos.yml',
  'createkit/build.sh',
  'createkit/macos-handoff.mjs',
  'createkit/circleci-macos.mjs',
  'createkit/companion.sh',
]

function tree(ref, paths) {
  return createHash('sha256')
    .update(git('ls-tree', '-rz', ref, '--', ...paths))
    .digest('hex')
}

const base = process.argv[2]
const release = process.env.GITHUB_EVENT_NAME === 'push'
for (const [target, paths] of Object.entries(inputs)) {
  const validation = [...shared, ...paths, ...ci, 'createkit/targets.mjs']
  if (target === 'macos') validation.push(...macCI)

  const product = [
    `apps/${target}`,
    'VERSION',
    `:!apps/${target}/tests`,
    `:!apps/${target}/Tests`,
    `:!apps/${target}/test.sh`,
    `:!apps/${target}/format.sh`,
    `:!apps/${target}/lint.sh`,
    `:!apps/${target}/check-format.sh`,
    `:!apps/${target}/.swift-format`,
  ]
  if (target === 'macos' || target === 'android') product.push('apps/nearby')
  if (target === 'macos') product.push('apps/core')
  const scope = release ? product : validation
  const changed = git('diff', '--name-only', '-z', base, 'HEAD', '--', ...scope).length > 0
  const selected = changed && (!release || target === 'android' || target === 'macos')
  appendFileSync(
    process.env.GITHUB_OUTPUT,
    `${target}=${selected}\n${target}_key=${tree('HEAD', validation)}\n`,
  )
  console.log(target, selected ? 'selected' : 'skipped')
}
