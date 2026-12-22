import assert from 'node:assert/strict'
import { test } from 'node:test'

for (const scenario of [
  'runner-recovered',
  'runner-exhausted',
  'delayed-run',
  'no-pipeline',
  'success',
  'failure',
  'capacity',
  'cancelled',
  'running-cancelled',
]) {
  test(`macOS routing: ${scenario}`, async (t) => {
    const original = process.env
    process.env = {
      ...original,
      GITHUB_EVENT_NAME: 'pull_request',
      CIRCLECI_TOKEN: 'fixture',
      CIRCLECI_PROJECT_SLUG: 'fixture',
      CIRCLECI_PIPELINE_DEFINITION_ID: ['no-pipeline', 'cancelled'].includes(scenario)
        ? ''
        : 'fixture',
      RELEASE_BRANCH: 'feat/transfer',
      GITHUB_REPOSITORY: 'owner/repo',
      RELEASE_SHA: 'a'.repeat(40),
    }
    t.after(() => {
      process.env = original
    })
    let reads = 0
    let dispatches = 0
    let probed = false
    let cancelled = false
    let fallback = false
    let now = 0
    t.mock.method(Date, 'now', () => (now += 310000))
    t.mock.method(globalThis, 'fetch', async (url, options) => {
      const path = new URL(url).pathname
      if (path.endsWith('/dispatches')) {
        dispatches++
        assert.equal(JSON.parse(options.body).ref, 'feat/transfer')
        return Response.json({ workflow_run_id: 7 })
      }
      if (path.endsWith('/project/fixture')) return Response.json({ id: 'project-id' })
      if (path.endsWith('/projects/project-id/pipeline-definitions')) {
        if (scenario === 'no-pipeline') {
          probed = true
          return Response.json({ items: [] })
        }
        return Response.json({ items: [{ id: 'resolved' }] })
      }
      if (path.endsWith('/projects/project-id/pipeline-definitions/resolved')) {
        const repo = { full_name: 'Owner/Repo' }
        return Response.json({
          id: 'resolved',
          config_source: { repo, file_path: './.circleci/config.yml' },
          checkout_source: { repo },
        })
      }
      if (scenario.startsWith('runner-')) {
        if (path.endsWith('/runs/7'))
          return Response.json({
            status: 'completed',
            conclusion: scenario === 'runner-recovered' && dispatches === 2 ? 'success' : 'failure',
          })
        if (path.endsWith('/jobs'))
          return Response.json({ jobs: [{ conclusion: 'cancelled', runner_id: 0, steps: null }] })
      }
      if (path.endsWith('/runs/7') && scenario === 'delayed-run') {
        if (++reads === 1) return new Response(null, { status: 404 })
        return Response.json({ status: 'completed', conclusion: 'success' })
      }
      if (path.endsWith('/runs/7') && scenario === 'no-pipeline')
        return Response.json(
          probed ? { status: 'completed', conclusion: 'success' } : { status: 'queued' },
        )
      if (path.endsWith('/runs/7'))
        return Response.json(
          scenario === 'capacity'
            ? { status: 'queued' }
            : { status: 'completed', conclusion: scenario.replace('running-', '') },
        )
      if (path.endsWith('/jobs'))
        return Response.json({
          jobs: [{ status: 'queued', runner_id: scenario === 'running-cancelled' ? 1 : 0 }],
        })
      if (path.endsWith('/cancel')) {
        cancelled = true
        return new Response(null, { status: 204 })
      }
      if (path.endsWith('/pipeline/run')) {
        assert.equal(cancelled, scenario === 'capacity')
        assert.equal(
          JSON.parse(options.body).definition_id,
          scenario === 'cancelled' ? 'resolved' : 'fixture',
        )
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
    if (scenario === 'failure' || scenario === 'runner-exhausted')
      await assert.rejects(run, /macOS job: failure/)
    else if (scenario === 'running-cancelled') await assert.rejects(run, /macOS job: cancelled/)
    else await run
    assert.equal(
      dispatches,
      scenario === 'runner-recovered' ? 2 : scenario === 'runner-exhausted' ? 3 : 1,
    )
    if (scenario === 'delayed-run') assert.equal(reads, 2)
    if (scenario === 'no-pipeline') {
      assert.equal(probed, true)
      assert.equal(cancelled, false)
    }
    assert.equal(fallback, scenario === 'capacity' || scenario === 'cancelled')
  })
}
