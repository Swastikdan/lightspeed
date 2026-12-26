import tailwindcss from '@tailwindcss/vite'
import { defineConfig } from 'astro/config'

export default defineConfig({
  site: 'https://lightspeedapp.vercel.app',
  outDir: './dist',
  publicDir: './public',
  build: {
    format: 'directory',
  },
  vite: {
    // Keep client modules external for the production script policy.
    build: { assetsInlineLimit: 0 },
    plugins: [tailwindcss()],
  },
})
