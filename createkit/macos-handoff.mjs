import { prepareCircle } from './circleci-macos.mjs'

const release = process.env.GITHUB_EVENT_NAME === 'push'
const runCircle = await prepareCircle(release)
await runCircle()
