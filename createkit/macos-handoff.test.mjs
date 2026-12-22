import assert from 'node:assert/strict'
import { test } from 'node:test'

for (const scenario of ['success', 'discovered', 'no-pipeline', 'failure']) {
  test(`macOS CircleCI routing: ${scenario}`, async (t) => {
    const original = process.env
    process.env = {
      ...original,
      GITHUB_EVENT_NAME: 'pull_request',
      CIRCLECI_TOKEN: 'fixture',
      CIRCLECI_PROJECT_SLUG: 'fixture',
      CIRCLECI_PIPELINE_DEFINITION_ID:
        scenario === 'discovered' || scenario === 'no-pipeline' ? '' : 'fixture',
      RELEASE_BRANCH: 'feat/transfer',
      GITHUB_REPOSITORY: 'owner/repo',
      RELEASE_SHA: 'a'.repeat(40),
      LIGHTSPEED_VERSION: '0.0.20',
      LIGHTSPEED_BUILD: '20',
    }
    t.after(() => {
      process.env = original
    })
    let ran = false
    t.mock.method(globalThis, 'fetch', async (url, options) => {
      const path = new URL(url).pathname
      if (path.endsWith('/project/fixture')) return Response.json({ id: 'project-id' })
      if (path.endsWith('/projects/project-id/pipeline-definitions')) {
        if (scenario === 'no-pipeline') return Response.json({ items: [] })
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
      if (path.endsWith('/pipeline/run')) {
        const body = JSON.parse(options.body)
        assert.equal(body.definition_id, scenario === 'discovered' ? 'resolved' : 'fixture')
        assert.equal(body.config.branch, 'feat/transfer')
        assert.equal(body.checkout.branch, 'feat/transfer')
        assert.equal(body.parameters.sha, process.env.RELEASE_SHA)
        ran = true
        return Response.json({ id: 'circle' })
      }
      if (path.endsWith('/circle/workflow'))
        return Response.json({
          items: [
            {
              name: 'macos',
              id: 'w',
              status: scenario === 'failure' ? 'failed' : 'success',
            },
          ],
        })
      if (path.endsWith('/w/job'))
        return Response.json({ items: [{ name: 'macos', status: 'success', job_number: 1 }] })
      throw Error(path)
    })
    const run = import(`./macos-handoff.mjs?${scenario}`)
    if (scenario === 'no-pipeline') await assert.rejects(run, /0 matching pipelines/)
    else if (scenario === 'failure') await assert.rejects(run, /ended with status failed/)
    else await run
    assert.equal(ran, scenario !== 'no-pipeline')
  })
}
