import { execFile } from 'node:child_process'
import { setTimeout as delay } from 'node:timers/promises'
import { promisify } from 'node:util'
import { prepareCircle } from './circleci-macos.mjs'

const exec = promisify(execFile)
const env = process.env
const release = env.GITHUB_EVENT_NAME === 'push'
const repo = env.GITHUB_REPOSITORY
const inputs = {
  version: env.LIGHTSPEED_VERSION,
  build_number: env.LIGHTSPEED_BUILD,
  sha: env.RELEASE_SHA,
  package: String(release),
}

async function github(path, options = {}, retries = 5) {
  const response = await fetch(`https://api.github.com/repos/${repo}/actions/${path}`, {
    headers: {
      Authorization: `Bearer ${env.GH_TOKEN}`,
      'Content-Type': 'application/json',
      'X-GitHub-Api-Version': '2026-03-10',
    },
    signal: AbortSignal.timeout(30000),
    ...options,
  })
  // A newly dispatched run can take a few seconds to appear in the read API.
  // Never replay a dispatch or cancellation.
  if (response.status === 404 && !options.method && retries > 0) {
    await delay(1000 * 2 ** (5 - retries))
    return github(path, options, retries - 1)
  }
  if (!response.ok) throw new Error(`GitHub ${path}: HTTP ${response.status}`)
  return response.status === 204 ? null : response.json()
}

let fallback
async function runGitHub(retriesLeft) {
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
  let deadline = Date.now() + 5 * 60000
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
        // GitHub reports a failed run with a cancelled, unassigned job
        // when the hosted runner pool exhausts its acquisition attempts.
        if (run.conclusion === 'failure' && !started && retriesLeft > 0) {
          const { jobs } = await github(`runs/${id}/jobs`)
          if (
            jobs.length === 1 &&
            jobs[0].conclusion === 'cancelled' &&
            !jobs[0].runner_id &&
            !jobs[0].steps?.length
          ) {
            console.warn('No hosted Mac runner assigned. Retrying the same revision.')
            return runGitHub(retriesLeft - 1)
          }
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
          try {
            fallback = await prepareCircle(release)
          } catch (error) {
            console.warn(`CircleCI unavailable. Keeping GitHub queued. ${error.message}`)
            deadline = Infinity
            continue
          }
          // A runner may have picked up the job during pipeline discovery.
          const latest = await github(`runs/${id}/jobs`)
          if (latest.jobs.some((job) => job.runner_id)) {
            started = true
            continue
          }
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

if (!(await runGitHub(2))) {
  console.log('GitHub macOS runner unavailable. Starting CircleCI.')
  const runCircle = fallback ?? (await prepareCircle(release))
  await runCircle()
}
