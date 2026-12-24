import MarkdownIt from 'markdown-it'

// GitHub notes are untrusted. Keep raw HTML escaped and prevent remote image requests.
const markdown = new MarkdownIt({ html: false }).disable('image')

export function renderNotes(body: string | null) {
  const notes = body?.replace(/\n*\[Pull request #\d+\]\([^)]+\)\s*$/, '').trim()
  return markdown.render(notes || 'View release details on GitHub.')
}
