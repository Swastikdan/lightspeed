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
    plugins: [tailwindcss()],
  },
})
