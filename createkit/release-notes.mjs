// Read the PR as data, never as a shell command or workflow expression.
import { readFileSync } from 'node:fs'

const pr = JSON.parse(readFileSync(0, 'utf8'))
const lines = (pr.body ?? '').replace(/<!--[\s\S]*?-->/g, '').split(/\r?\n/)
const start = lines.findIndex((line) => /^##\s+release notes\s*$/i.test(line))
const notes = []
if (start >= 0) {
  for (const line of lines.slice(start + 1)) {
    if (/^#{1,2}\s/.test(line)) break
    notes.push(line)
  }
}
console.log(notes.join('\n').trim() || pr.title)
console.log(`\n[Pull request #${pr.number}](${pr.html_url})`)
