import assert from 'node:assert/strict'
import { test } from 'node:test'

for (const scenario of ['success', 'failure', 'capacity']) {
  test(`macOS routing: ${scenario}`, async (t) => {
    const original = process.env
    process.env = {
      ...original,
      GITHUB_EVENT_NAME: 'pull_request',
      CIRCLECI_TOKEN: 'fixture',
      CIRCLECI_PROJECT_SLUG: 'fixture',
      CIRCLECI_PIPELINE_DEFINITION_ID: 'fixture',
      RELEASE_SHA: 'a'.repeat(40),
    }
    t.after(() => {
      process.env = original
    })
    let cancelled = false
    let fallback = false
    let now = 0
    t.mock.method(Date, 'now', () => (now += 310000))
    t.mock.method(globalThis, 'fetch', async (url, options) => {
      const path = new URL(url).pathname
      if (path.endsWith('/dispatches')) return Response.json({ workflow_run_id: 7 })
      if (path.endsWith('/runs/7'))
        return Response.json(
          scenario === 'capacity'
            ? { status: 'queued' }
            : { status: 'completed', conclusion: scenario },
        )
      if (path.endsWith('/jobs'))
        return Response.json({ jobs: [{ status: 'queued', runner_id: 0 }] })
      if (path.endsWith('/cancel')) {
        cancelled = true
        return new Response(null, { status: 204 })
      }
      if (path.endsWith('/pipeline/run')) {
        assert.ok(cancelled)
        assert.equal(JSON.parse(options.body).parameters.sha, process.env.RELEASE_SHA)
        fallback = true
        return Response.json({ id: 'circle' })
      }
      if (path.endsWith('/circle/workflow'))
        return Response.json({ items: [{ name: 'macos-fallback', id: 'w', status: 'success' }] })
      if (path.endsWith('/w/job'))
        return Response.json({ items: [{ name: 'macos', status: 'success', job_number: 1 }] })
      throw Error(path)
    })
    const run = import(`./macos-handoff.mjs?${scenario}`)
    if (scenario === 'failure') await assert.rejects(run, /macOS job: failure/)
    else await run
    assert.equal(fallback, scenario === 'capacity')
  })
}
