import { sveltekit } from '@sveltejs/kit/vite'
import tailwindcss from '@tailwindcss/vite'
import { defineConfig } from 'vitest/config'

/** This folder as the start of a glob: in a glob a backslash escapes (so Windows' `C:\…` never
 *  matched, and rune tests ran as server code, where $effect does not run), and brackets or
 *  parentheses in a folder's name mean something. */
const here = import.meta.dirname
  .replaceAll('\\', '/')
  .replace(/[*?[\]{}()!@+|]/g, '\\$&')

export default defineConfig({
  plugins: [tailwindcss(), sveltekit()],
  ssr: {
    noExternal: ['@xyflow/svelte'],
  },
  // Rune tests (*.svelte.test.ts) need Svelte's client build, where $effect runs.
  resolve: process.env.VITEST ? { conditions: ['browser'] } : undefined,
  test: {
    include: ['src/**/*.test.ts'],
    // An absolute glob: a relative `**` does not cross a folder whose name starts with a dot.
    testTransformMode: {
      web: [`${here}/src/**/*.svelte.test.ts`],
    },
  },
})
