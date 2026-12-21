import assert from 'node:assert/strict'
import { test } from 'node:test'
import { selectDefinition } from './circleci-macos.mjs'

const project = { vcs_info: { vcs_url: 'https://github.com/Owner/Repo.git' } }
const config = { file_path: '/.circleci/config.yml', repo: { external_id: '123' } }
const pipeline = { id: 'mac', config_source: config }

test('CircleCI matches normalized config paths and repository IDs with default checkout', () => {
  assert.equal(selectDefinition([pipeline], project, 'owner/repo', '123'), 'mac')
  assert.equal(selectDefinition([{ id: 'only' }], project, 'owner/repo', '123'), 'only')
})

test('CircleCI rejects conflicting checkout, config, project or ambiguous matches', () => {
  for (const items of [
    [],
    [{ ...pipeline, checkout_source: { repo: { full_name: 'other/repo' } } }],
    [{ ...pipeline, config_source: { ...config, file_path: '.circleci/deploy.yml' } }],
    [{ ...pipeline, config_source: { ...config, repo: { external_id: '456' } } }],
    [pipeline, { ...pipeline, id: 'other' }],
  ])
    assert.throws(() => selectDefinition(items, project, 'owner/repo', '123'), /matching pipelines/)
  assert.throws(
    () => selectDefinition([{ id: 'only' }], project, 'other/repo', '456'),
    /0 matching/,
  )
})
