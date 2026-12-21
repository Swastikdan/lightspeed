import { execFile } from 'node:child_process'
import { setTimeout as delay } from 'node:timers/promises'
import { promisify } from 'node:util'
import { runCircle } from './circleci-macos.mjs'

const exec = promisify(execFile)
const env = process.env
const release = env.GITHUB_EVENT_NAME === 'push'
const repo = env.GITHUB_REPOSITORY
const inputs = {
  version: env.LIGHTSPEED_VERSION,
  build_number: env.LIGHTSPEED_BUILD,
  source_run: env.GITHUB_RUN_ID,
  sha: env.RELEASE_SHA,
  package: String(release),
}

async function github(path, options = {}) {
  const response = await fetch(`https://api.github.com/repos/${repo}/actions/${path}`, {
    headers: {
      Authorization: `Bearer ${env.GH_TOKEN}`,
      'Content-Type': 'application/json',
      'X-GitHub-Api-Version': '2026-03-10',
    },
    signal: AbortSignal.timeout(30000),
    ...options,
  })
  if (!response.ok) throw new Error(`GitHub ${path}: HTTP ${response.status}`)
  return response.status === 204 ? null : response.json()
}

async function runGitHub() {
  const result = await github('workflows/macos.yml/dispatches', {
    method: 'POST',
    body: JSON.stringify({ ref: env.RELEASE_BRANCH, inputs }),
  })
  const id = result?.workflow_run_id
  if (!Number.isSafeInteger(id)) throw new Error('Missing dispatched workflow ID')
  console.log(`GitHub macOS job: https://github.com/${repo}/actions/runs/${id}`)
  const cancel = () => github(`runs/${id}/cancel`, { method: 'POST' })
  const cleanup = () => cancel().finally(() => process.exit(1))
  process.once('SIGTERM', cleanup)
  process.once('SIGINT', cleanup)
  const deadline = Date.now() + 5 * 60000
  let started = false
  try {
    for (;;) {
      const run = await github(`runs/${id}`)
      if (run.status === 'completed') {
        if (run.conclusion === 'startup_failure') return false
        if (run.conclusion === 'cancelled' && !started) {
          const { jobs } = await github(`runs/${id}/jobs`)
          if (!jobs.some((job) => job.runner_id)) return false
        }
        if (run.conclusion !== 'success') throw new Error(`macOS job: ${run.conclusion}`)
        if (release) {
          await exec('gh', [
            'run',
            'download',
            String(id),
            '--repo',
            repo,
            '-n',
            'lightspeed-release-assets',
            '-D',
            'dist',
          ])
        }
        return true
      }
      if (!started) {
        const { jobs } = await github(`runs/${id}/jobs`)
        started = jobs.some((job) => job.runner_id)
        if (!started && Date.now() >= deadline) {
          await cancel()
          return false
        }
      }
      await delay(15000)
    }
  } finally {
    process.off('SIGTERM', cleanup)
    process.off('SIGINT', cleanup)
  }
}

if (!(await runGitHub())) {
  console.log('GitHub macOS runner unavailable. Starting CircleCI.')
  if (env.SOURCE_RUN) {
    const { stdout } = await exec('bash', ['createkit/companion.sh'])
    for (const line of stdout.trim().split('\n')) {
      const [key, value] = line.split('=')
      if (key === 'APK_ARTIFACT' || key === 'APK_DIGEST') env[key] = value
    }
  }
  await runCircle(release)
}
