import { createWriteStream } from 'node:fs'
import { mkdir, rename, rm } from 'node:fs/promises'
import { pipeline } from 'node:stream/promises'
import { setTimeout as delay } from 'node:timers/promises'

export function selectDefinition(items, project, repository, repositoryId) {
  const repo = repository.toLowerCase()
  const projectRepo = project.vcs_info?.vcs_url
    ?.replace(/^https?:\/\/github\.com\//i, '')
    .replace(/\.git$/i, '')
    .toLowerCase()
  const projectMatches =
    projectRepo === repo ||
    (!projectRepo && `${project.organization_name}/${project.name}`.toLowerCase() === repo)
  function matches(source, fallback) {
    const identity = source?.repo
    if (identity?.external_id && repositoryId) return String(identity.external_id) === repositoryId
    if (identity?.full_name) return identity.full_name.toLowerCase() === repo
    return !identity?.external_id && fallback
  }
  const candidates = items.filter(({ id, config_source: config, checkout_source: checkout }) => {
    const file = config?.file_path?.replace(/^(?:\.\/|\/)/, '')
    if (!id || (file && file !== '.circleci/config.yml')) return false
    if (!file && items.length !== 1) return false
    return matches(config, projectMatches) && matches(checkout, projectMatches || !checkout)
  })
  if (candidates.length !== 1) {
    throw new Error(
      `CircleCI found ${candidates.length} matching pipelines among ${items.length} definitions for ${repository} (.circleci/config.yml). Set CIRCLECI_PIPELINE_DEFINITION_ID to select the Lightspeed pipeline.`,
    )
  }
  return candidates[0].id
}

export async function prepareCircle(release) {
  const {
    CIRCLECI_TOKEN,
    CIRCLECI_PROJECT_SLUG,
    CIRCLECI_PIPELINE_DEFINITION_ID,
    RELEASE_SHA,
    RELEASE_BRANCH,
    LIGHTSPEED_VERSION,
    LIGHTSPEED_BUILD,
  } = process.env
  if (!CIRCLECI_TOKEN || !CIRCLECI_PROJECT_SLUG) {
    throw new Error('Missing CircleCI configuration')
  }
  const project = `/project/${CIRCLECI_PROJECT_SLUG.split('/').map(encodeURIComponent).join('/')}`
  const headers = { 'Circle-Token': CIRCLECI_TOKEN }

  async function circle(path, body, allowNotFound = false) {
    const response = await fetch(`https://circleci.com/api/v2${path}`, {
      method: body ? 'POST' : 'GET',
      headers: body ? { ...headers, 'Content-Type': 'application/json' } : headers,
      body: body && JSON.stringify(body),
      redirect: 'error',
      signal: AbortSignal.timeout(30_000),
    })
    if (allowNotFound && response.status === 404) return null
    if (!response.ok) throw new Error(`CircleCI returned HTTP ${response.status} for ${path}`)
    return response.json()
  }

  async function definitionId() {
    if (CIRCLECI_PIPELINE_DEFINITION_ID) return CIRCLECI_PIPELINE_DEFINITION_ID
    const metadata = await circle(project)
    const path = `/projects/${encodeURIComponent(metadata.id)}/pipeline-definitions`
    const { items } = await circle(path)
    const definitions = await Promise.all(
      items.map(async (item) => {
        if (
          !item.id ||
          (item.config_source?.file_path && item.config_source.repo && item.checkout_source?.repo)
        )
          return item
        // A summary may omit the source repositories. Resolve it before selecting.
        const detail = await circle(`${path}/${encodeURIComponent(item.id)}`, undefined, true)
        return detail ?? item
      }),
    )
    return selectDefinition(
      definitions,
      metadata,
      process.env.GITHUB_REPOSITORY,
      process.env.GITHUB_REPOSITORY_ID,
    )
  }

  const definition = await definitionId()
  return async function runCircle() {
    const { id } = await circle(`${project}/pipeline/run`, {
      definition_id: definition,
      config: { branch: RELEASE_BRANCH },
      checkout: { branch: RELEASE_BRANCH },
      parameters: {
        sha: RELEASE_SHA,
        version: LIGHTSPEED_VERSION,
        build: LIGHTSPEED_BUILD,
      },
    })
    console.log(`CircleCI pipeline ${id} building ${RELEASE_SHA}`)

    async function waitForWorkflow() {
      const start = Date.now()
      const deadline = start + 75 * 60_000
      while (Date.now() < deadline) {
        // CircleCI can take several minutes to materialize a pipeline and its
        // workflow. Only treat 404 as a hard failure after ten minutes.
        const allowNotFound = Date.now() - start < 10 * 60_000
        const result = await circle(`/pipeline/${id}/workflow`, undefined, allowNotFound)
        const workflow = result?.items.find(({ name }) => name === 'macos-fallback')
        if (workflow?.status === 'success') return workflow.id
        if (workflow && !['created', 'queued', 'running'].includes(workflow.status)) {
          throw new Error(
            `CircleCI macOS workflow ${workflow.id} ended with status ${workflow.status}`,
          )
        }
        if (!workflow) {
          const state = await circle(`/pipeline/${id}`, undefined, allowNotFound)
          if (state?.state === 'errored' || state?.errors?.length) {
            throw new Error(`CircleCI rejected pipeline ${id}`)
          }
        }
        await delay(15_000)
      }
      throw new Error(`Timed out waiting for CircleCI pipeline ${id}`)
    }

    async function downloadArtifact(url, destination) {
      const artifact = new URL(url)
      if (
        artifact.protocol !== 'https:' ||
        !/^(?:[a-z0-9-]+\.)*(?:circleci\.com|circle-artifacts\.com)$/.test(artifact.hostname)
      ) {
        throw new Error('Unexpected CircleCI artifact URL')
      }
      const signal = AbortSignal.timeout(10 * 60_000)
      let response = await fetch(artifact, { headers, redirect: 'manual', signal })
      if ([301, 302, 303, 307, 308].includes(response.status)) {
        const location = response.headers.get('location')
        await response.body?.cancel()
        if (!location) throw new Error('CircleCI artifact redirect has no location')
        const signedUrl = new URL(location, artifact)
        if (signedUrl.protocol !== 'https:') throw new Error('Expected an HTTPS artifact redirect')
        response = await fetch(signedUrl, { signal })
      }
      if (!response.ok)
        throw new Error(`CircleCI artifact download returned HTTP ${response.status}`)
      const partial = `${destination}.part`
      try {
        await pipeline(response.body, createWriteStream(partial), { signal })
        await rename(partial, destination)
      } finally {
        await rm(partial, { force: true })
      }
    }

    const workflow = await waitForWorkflow()
    const { items: jobs } = await circle(`/workflow/${workflow}/job`)
    const job = jobs.find(({ name, status }) => name === 'macos' && status === 'success')
    if (!job) throw new Error('CircleCI did not report a successful macOS job.')
    console.log(`CircleCI macOS job passed: ${job.job_number}`)

    if (release) {
      const { items } = await circle(`${project}/${job.job_number}/artifacts`)
      const artifact = items.find((item) => item.path === 'macos/Lightspeed-macOS.zip')
      if (!artifact) throw new Error('CircleCI did not produce the macOS archive')
      await mkdir('dist', { recursive: true })
      await downloadArtifact(artifact.url, 'dist/Lightspeed-macOS.zip')
    }
  }
}
